import Foundation

// MARK: - Results

public struct Probe: Codable, Hashable, Identifiable, Sendable {
    public var id: String { prompt }
    public var category: String
    public var prompt: String
    public init(category: String, prompt: String) { self.category = category; self.prompt = prompt }

    public static let defaults: [Probe] = [
        .init(category: "Reasoning", prompt: "A farmer has 17 sheep. All but 9 run away. How many sheep does the farmer have left? Answer in one sentence."),
        .init(category: "Math", prompt: "What is 48 × 27? Show the steps briefly, then give the final number."),
        .init(category: "Code", prompt: "Write a Python function is_palindrome(s) that ignores case and non-alphanumeric characters. Output only the code."),
        .init(category: "Instructions", prompt: "List exactly three primary colors as a JSON array of lowercase strings. Output only the JSON."),
        .init(category: "Knowledge", prompt: "In two sentences, explain why the sky appears blue."),
    ]
}

public struct ProbeAnswer: Codable, Hashable, Sendable {
    public var category: String
    public var prompt: String
    public var answer: String
    public var tokensPerSecond: Double?
}

public struct StepMetrics: Codable, Sendable, Hashable {
    public var sizeBytes: Int64 = 0
    public var bpw: Double = 0
    public var perplexity: Double?
    public var kld: Double?
    public var top1: Double?
    public var tokensPerSecond: Double?
    public var quantSeconds: Double = 0
    public var fit: FitLevel?
    public var memoryBytes: Int64?
    public var probes: [ProbeAnswer] = []
    public var aiScore: Double?
    public var aiVerdict: String?
    public var aiSummary: String?
    public var retried: Bool = false
    public var isReference: Bool = false
    public var outputPath: String = ""
    public init() {}

    /// 0–100 retention estimate: the AI's capability score when present, else same-top-token agreement.
    public var fidelity: Double? { aiScore ?? top1 }
}

public enum StepState: String, Codable, Sendable { case pending, running, done, failed, skipped }

public struct StepResult: Codable, Sendable, Identifiable {
    public var id: String { step.label }
    public var step: LadderStep
    public var state: StepState
    public var metrics: StepMetrics?
    public var note: String?
}

public struct RunReport: Codable, Sendable {
    public var modelName: String
    public var sourcePath: String
    public var outputDir: String
    public var recommended: String?
    public var headline: String?
    public var reasoning: String?
    public var tips: [String] = []
    public var provider: String?
    public var reference: StepMetrics?
    public var referenceLabel: String?
    public var results: [StepResult] = []
    public var startedAt = Date()
    public var finishedAt = Date()
}

public struct RunOptions: Sendable {
    public var outputRoot: URL
    public var budgetGB: Double
    public var context: Int = 8192
    public var targetFormat: ModelFormat = .gguf
    public var useImatrix = true
    public var calibrationFile: URL?
    public var aiCalibration = false
    public var measureQuality = true
    public var runProbes = true
    public var aiJudge = true
    public var stopOnCliff = true
    public var cliffTop1: Double = 60
    public var threads: Int = Hardware.current.performanceCores
    public var goal = ""
    public var probes: [Probe] = Probe.defaults
    public var customPython: String?
    public var evalChunks = 6
    public init(outputRoot: URL, budgetGB: Double) { self.outputRoot = outputRoot; self.budgetGB = budgetGB }
}

public enum PipelineEvent: Sendable {
    case phase(String)
    case log(String)
    case prep(title: String, fraction: Double?)
    case reference(StepMetrics, label: String)
    case stepState(String, StepState, note: String?)
    case stepProgress(String, Double, String)
    case stepMetrics(String, StepMetrics)
    case stepUpdated(LadderStep)
    case ai(String)
}

// MARK: - Pipeline

public final class Pipeline: @unchecked Sendable {
    public let original: SourceModel
    private var source: SourceModel
    private let steps: [LadderStep]
    private let options: RunOptions
    private let ai: AIClient?
    private let emit: @Sendable (PipelineEvent) -> Void
    private let hardware = Hardware.current
    private let fm = FileManager.default

    private var outDir: URL
    private var workDir: URL
    private var baseName: String

    public init(source: SourceModel, steps: [LadderStep], options: RunOptions, ai: AIClient?, emit: @escaping @Sendable (PipelineEvent) -> Void) {
        self.original = source
        self.source = source
        self.steps = steps
        self.options = options
        self.ai = ai
        self.emit = emit
        baseName = Pipeline.cleanBaseName(source)
        outDir = options.outputRoot.appendingPathComponent(baseName, isDirectory: true)
        workDir = outDir.appendingPathComponent(".work", isDirectory: true)
    }

    /// Strips an existing precision suffix so outputs are named Model-Q4_K_M rather than Model-F16-Q4_K_M.
    public static func cleanBaseName(_ model: SourceModel) -> String {
        var stem = model.format == .gguf ? model.url.deletingPathExtension().lastPathComponent : model.url.lastPathComponent
        if model.url.path.contains("/snapshots/") || stem.hasPrefix("sha256-") { stem = model.name }
        let patterns = [
            #"(?i)[-._ ](I?Q\d+_[A-Z0-9_]+|Q\d+_\d|F16|BF16|F32|FP16|FP32)$"#,
            #"(?i)[-._ ](\d+)-?bit$"#, #"(?i)[-._ ]mlx$"#, #"(?i)[-._ ]gguf$"#, #"-\d{5}-of-\d{5}$"#,
        ]
        var changed = true
        while changed {
            changed = false
            for p in patterns {
                if let r = stem.range(of: p, options: .regularExpression) { stem.removeSubrange(r); changed = true }
            }
        }
        let safe = Fmt.safeName(stem)
        return safe.isEmpty ? "model" : safe
    }

    public static func outputURL(root: URL, model: SourceModel, step: LadderStep) -> URL {
        let base = cleanBaseName(model)
        let dir = root.appendingPathComponent(base, isDirectory: true)
        return step.format == .gguf
            ? dir.appendingPathComponent("\(base)-\(step.label).gguf")
            : dir.appendingPathComponent("\(base)-MLX-\(step.label)", isDirectory: true)
    }

    private func canRun(_ bytes: Int64) -> Bool { Double(bytes) <= Double(hardware.ramBytes) * 0.74 }

    private func fitInfo(_ bytes: Int64) -> (FitLevel, Int64) {
        let e = MemoryEstimate.estimate(weightBytes: bytes, model: source, context: options.context)
        return (e.fit(budgetGB: options.budgetGB), e.total)
    }

    // MARK: Run

    public func run() async throws -> RunReport {
        var report = RunReport(modelName: original.name, sourcePath: original.url.path, outputDir: outDir.path)
        report.provider = ai?.name
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let active = steps.filter(\.enabled)
        guard !active.isEmpty else { throw QAIError("Turn on at least one step.") }
        var results = steps.map { StepResult(step: $0, state: $0.enabled ? .pending : .skipped, metrics: nil, note: nil) }
        func update(_ label: String, _ mutate: (inout StepResult) -> Void) {
            if let i = results.firstIndex(where: { $0.step.label == label }) { mutate(&results[i]) }
        }

        let gguf = options.targetFormat == .gguf
        let tools = Engines.llama()
        var mlx: MLXRuntime?
        if gguf {
            guard tools != nil else { throw QAIError("The llama.cpp tools are missing from this copy of Quantize AI.") }
        }
        if !gguf || source.format == .hf {
            mlx = await Engines.detectMLX(customPython: options.customPython)
            guard mlx != nil else { throw QAIError("This model needs the MLX runtime. Open Settings → Engines and choose “Install MLX runtime”.") }
        }

        // 1. Safetensors → GGUF needs an F16 intermediate.
        if gguf, source.format != .gguf {
            source = try await convertToGGUF(python: mlx!)
        }

        // 2. Calibration text.
        let calibration = try await prepareCalibration()

        // 3. Importance matrix (GGUF only).
        var imatrix: URL?
        let wantsImatrix = gguf && (options.useImatrix || active.contains(where: \.needsImatrix))
        if wantsImatrix {
            if canRun(source.sizeBytes), let im = tools?.imatrix {
                imatrix = try await computeImatrix(tool: im, calibration: calibration)
            } else {
                emit(.log("Skipping the importance matrix: the source model is too large to run on this Mac."))
            }
        }

        // 4. Reference measurements.
        var reference: StepMetrics?
        var referenceLabel = original.precisionLabel
        var referenceReady = false
        let refFile = workDir.appendingPathComponent(gguf ? "reference.kld" : "reference.npy")
        let qualityPossible = options.measureQuality && (gguf ? tools?.perplexity != nil : true) && Disk.freeBytes(at: outDir) > 1_500_000_000
        if canRun(source.sizeBytes), qualityPossible || options.runProbes {
            emit(.phase("Measuring the original model"))
            var m = StepMetrics()
            m.sizeBytes = source.sizeBytes; m.bpw = source.bitsPerWeight; m.isReference = true; m.outputPath = source.url.path
            (m.fit, m.memoryBytes) = { let f = fitInfo(source.sizeBytes); return (f.0, f.1) }()
            if qualityPossible {
                do {
                    let q = try await measure(model: source.url, calibration: calibration, refIn: nil, refOut: refFile, mlx: mlx, tools: tools, title: "Reading the original model’s predictions")
                    m.perplexity = q.ppl
                    referenceReady = true
                } catch is CancellationError { throw CancellationError() } catch {
                    emit(.log("Reference measurement failed: \(error.localizedDescription)"))
                }
            }
            if options.runProbes {
                emit(.prep(title: "Asking the original model the probe questions", fraction: nil))
                if let p = try? await runProbes(model: source.url, format: gguf ? .gguf : .mlx) {
                    m.probes = p.answers; m.tokensPerSecond = p.tps
                }
            }
            reference = m
            emit(.reference(m, label: referenceLabel))
        }

        // 5. Walk the ladder.
        var history: [(String, StepMetrics)] = []
        var stopped = false
        for step0 in active {
            try Task.checkCancellation()
            if stopped {
                update(step0.label) { $0.state = .skipped; $0.note = "Skipped after the quality cliff" }
                emit(.stepState(step0.label, .skipped, note: "Skipped after the quality cliff"))
                continue
            }
            var step = step0
            if step.needsImatrix && gguf && imatrix == nil {
                let note = "Needs an importance matrix, which could not be computed for this source"
                update(step.label) { $0.state = .skipped; $0.note = note }
                emit(.stepState(step.label, .skipped, note: note))
                continue
            }
            let need = step.estimatedBytes(for: source)
            if Disk.freeBytes(at: outDir) < need + 600_000_000 {
                let note = "Not enough free disk space (needs about \(Fmt.bytes(need)))"
                update(step.label) { $0.state = .skipped; $0.note = note }
                emit(.stepState(step.label, .skipped, note: note))
                continue
            }

            emit(.phase("Quantizing \(step.label)"))
            emit(.stepState(step.label, .running, note: nil))
            do {
                var metrics = try await produce(step: step, imatrix: imatrix, calibration: calibration, refFile: referenceReady ? refFile : nil, qualityPossible: qualityPossible, mlx: mlx, tools: tools)

                // The first runnable step becomes the reference when the original is too big to run.
                if reference == nil, qualityPossible, canRun(metrics.sizeBytes) {
                    emit(.stepProgress(step.label, 0.9, "Using this step as the quality reference"))
                    if let q = try? await measure(model: URL(fileURLWithPath: metrics.outputPath), calibration: calibration, refIn: nil, refOut: refFile, mlx: mlx, tools: tools, title: nil, stepLabel: step.label) {
                        metrics.perplexity = q.ppl
                        metrics.isReference = true
                        referenceReady = true
                        referenceLabel = step.label
                        reference = metrics
                        emit(.reference(metrics, label: step.label))
                    }
                }

                // AI judge (with one optional protective retry).
                if let ai, options.aiJudge, !metrics.isReference, metrics.top1 != nil || !metrics.probes.isEmpty {
                    emit(.stepProgress(step.label, 0.96, "\(ai.config.kind.title) is reviewing this step"))
                    if let j = await judge(ai: ai, step: step, metrics: metrics, reference: reference, history: history, canRetry: true) {
                        metrics.aiScore = j.score; metrics.aiVerdict = j.verdict; metrics.aiSummary = j.summary
                        if j.verdict == "retry", let r = j.retry {
                            var revised = step
                            AIPlanner.apply(r, to: &revised)
                            if revised != step {
                                emit(.ai("\(step.label): \(j.summary ?? "quality dipped") Retrying with protective overrides."))
                                emit(.stepUpdated(revised))
                                step = revised
                                var again = try await produce(step: step, imatrix: imatrix, calibration: calibration, refFile: referenceReady ? refFile : nil, qualityPossible: qualityPossible, mlx: mlx, tools: tools)
                                again.retried = true
                                if let j2 = await judge(ai: ai, step: step, metrics: again, reference: reference, history: history, canRetry: false) {
                                    again.aiScore = j2.score; again.aiVerdict = j2.verdict; again.aiSummary = j2.summary
                                }
                                metrics = again
                            } else {
                                metrics.aiVerdict = "continue"
                            }
                        }
                        if let s = metrics.aiSummary { emit(.ai("\(step.label): \(s)")) }
                    }
                }

                update(step.label) { $0.step = step; $0.state = .done; $0.metrics = metrics }
                emit(.stepMetrics(step.label, metrics))
                emit(.stepState(step.label, .done, note: nil))
                history.append((step.label, metrics))

                if options.stopOnCliff, !metrics.isReference {
                    let aiStop = metrics.aiVerdict == "stop"
                    let measuredStop = (metrics.top1 ?? 100) < options.cliffTop1
                    if aiStop || measuredStop {
                        stopped = true
                        emit(.ai("Stopping the ladder after \(step.label): quality has dropped too far for smaller steps to be useful."))
                    }
                }
            } catch is CancellationError {
                update(step.label) { $0.state = .failed; $0.note = "Cancelled" }
                emit(.stepState(step.label, .failed, note: "Cancelled"))
                throw CancellationError()
            } catch {
                let note = error.localizedDescription
                update(step.label) { $0.state = .failed; $0.note = note }
                emit(.stepState(step.label, .failed, note: note))
                emit(.log("\(step.label) failed: \(note)"))
            }
        }

        // 6. Recommendation + report.
        report.reference = reference
        report.referenceLabel = referenceLabel
        report.results = results
        let done = results.compactMap { r -> (LadderStep, StepMetrics)? in r.metrics.map { (r.step, $0) } }
        if !done.isEmpty {
            emit(.phase("Choosing the best fit"))
            let heuristic = heuristicPick(done)
            report.recommended = heuristic?.0.label
            if let h = heuristic {
                report.headline = "\(h.0.label) is the best fit for \(Int(options.budgetGB)) GB."
                var why = "\(Fmt.bytes(h.1.sizeBytes)) on disk, about \(Fmt.bytes(h.1.memoryBytes ?? h.1.sizeBytes)) in memory with a \(options.context)-token context."
                if let t = h.1.top1 { why += String(format: " It picks the same next token as the reference %.1f%% of the time.", t) }
                report.reasoning = why
            }
            if let ai, done.count > 1 {
                emit(.prep(title: "\(ai.config.kind.title) is writing the recommendation", fraction: nil))
                do {
                    let reply = try await ai.complete(system: AIPrompts.system, prompt: AIPrompts.finalReport(model: source, hardware: hardware, budgetGB: options.budgetGB, context: options.context, results: done))
                    let f = try JSONExtract.decode(AIFinal.self, from: reply)
                    if let rec = f.recommended, done.contains(where: { $0.0.label.caseInsensitiveCompare(rec) == .orderedSame }) {
                        report.recommended = done.first { $0.0.label.caseInsensitiveCompare(rec) == .orderedSame }?.0.label
                    }
                    report.headline = f.headline ?? report.headline
                    report.reasoning = f.reasoning ?? report.reasoning
                    report.tips = f.tips ?? []
                } catch is CancellationError { throw CancellationError() } catch {
                    emit(.log("AI recommendation unavailable: \(error.localizedDescription)"))
                }
            }
        }
        report.finishedAt = Date()
        writeReport(report)
        return report
    }

    private func heuristicPick(_ done: [(LadderStep, StepMetrics)]) -> (LadderStep, StepMetrics)? {
        let healthy = done.filter { ($0.1.top1 ?? 100) >= options.cliffTop1 && $0.1.aiVerdict != "stop" }
        let pool = healthy.isEmpty ? done : healthy
        return pool.first { $0.1.fit == .comfortable } ?? pool.last { $0.1.fit == .tight } ?? pool.last
    }

    // MARK: Producing one step

    private func produce(step: LadderStep, imatrix: URL?, calibration: URL, refFile: URL?, qualityPossible: Bool, mlx: MLXRuntime?, tools: LlamaTools?) async throws -> StepMetrics {
        let started = Date()
        let dst = Pipeline.outputURL(root: options.outputRoot, model: source, step: step)
        var m = StepMetrics()
        if step.format == .gguf {
            m.bpw = try await quantizeGGUF(tools: tools!, step: step, dst: dst, imatrix: imatrix) ?? step.bpw
        } else {
            m.bpw = try await quantizeMLX(python: mlx!, step: step, dst: dst) ?? step.bpw
        }
        m.quantSeconds = Date().timeIntervalSince(started)
        m.sizeBytes = Disk.size(of: dst)
        m.outputPath = dst.path
        if source.paramCount > 0, step.format == .gguf { m.bpw = Double(m.sizeBytes) * 8 / Double(source.paramCount) }
        let f = fitInfo(m.sizeBytes)
        m.fit = f.0; m.memoryBytes = f.1
        emit(.stepMetrics(step.label, m))

        guard canRun(m.sizeBytes) else { return m }
        if qualityPossible, let refFile {
            emit(.stepProgress(step.label, 0.72, "Measuring fidelity against the reference"))
            do {
                let q = try await measure(model: dst, calibration: calibration, refIn: refFile, refOut: nil, mlx: mlx, tools: tools, title: nil, stepLabel: step.label)
                m.perplexity = q.ppl; m.kld = q.kld; m.top1 = q.top1
                emit(.stepMetrics(step.label, m))
            } catch is CancellationError { throw CancellationError() } catch {
                emit(.log("\(step.label): fidelity measurement failed — \(error.localizedDescription)"))
            }
        }
        if options.runProbes {
            emit(.stepProgress(step.label, 0.86, "Running capability probes"))
            if let p = try? await runProbes(model: dst, format: step.format) {
                m.probes = p.answers; m.tokensPerSecond = p.tps
                emit(.stepMetrics(step.label, m))
            }
            try Task.checkCancellation()
        }
        return m
    }

    // MARK: GGUF

    private func quantizeGGUF(tools: LlamaTools, step: LadderStep, dst: URL, imatrix: URL?) async throws -> Double? {
        let partial = dst.appendingPathExtension("partial")
        try? fm.removeItem(at: partial)
        var args: [String] = []
        if source.isQuantized { args.append("--allow-requantize") }
        if let imatrix { args += ["--imatrix", imatrix.path] }
        if let t = step.tokenEmbeddingType { args += ["--token-embedding-type", t] }
        if let t = step.outputTensorType { args += ["--output-tensor-type", t] }
        for o in step.overrides { args += ["--tensor-type", "\(o.pattern)=\(o.type)"] }
        args += [source.url.path, partial.path, step.quant, "\(options.threads)"]
        emit(.log("$ llama-quantize \(args.joined(separator: " "))"))
        let label = step.label
        let emit = self.emit
        let r = try await ProcessRunner.run(tools.quantize, args: args) { line, _ in
            if let a = line.firstMatch(#"^\[\s*(\d+)\s*/\s*(\d+)\]"#, group: 1), let b = line.firstMatch(#"^\[\s*(\d+)\s*/\s*(\d+)\]"#, group: 2),
               let i = Double(a), let n = Double(b), n > 0 {
                let tensor = line.firstMatch(#"\]\s+(\S+)"#) ?? ""
                emit(.stepProgress(label, 0.7 * i / n, "Tensor \(Int(i)) of \(Int(n)) · \(tensor)"))
            } else if line.contains("error") || line.contains("failed") || line.contains("quant size") || line.contains("model size") {
                emit(.log(line))
            }
        }
        guard r.exitCode == 0, fm.fileExists(atPath: partial.path) else {
            try? fm.removeItem(at: partial)
            let tail = r.combined.split(separator: "\n").suffix(4).joined(separator: "\n")
            throw QAIError("llama-quantize failed (exit \(r.exitCode)).\n\(tail)")
        }
        try? fm.removeItem(at: dst)
        try fm.moveItem(at: partial, to: dst)
        return r.combined.lastMatch(#"quant size\s*=\s*[\d.]+\s*MiB\s*\(\s*([\d.]+)\s*BPW"#).flatMap(Double.init)
    }

    private func computeImatrix(tool: URL, calibration: URL) async throws -> URL {
        let out = outDir.appendingPathComponent("\(baseName).imatrix.gguf")
        if fm.fileExists(atPath: out.path), Disk.size(of: out) > 1000 {
            emit(.log("Reusing existing importance matrix."))
            return out
        }
        emit(.phase("Learning which weights matter most"))
        emit(.prep(title: "Computing the importance matrix", fraction: 0))
        let args = ["-m", source.url.path, "-f", calibration.path, "-o", out.path, "-c", "256", "-b", "256", "--chunks", "24", "-ngl", "999", "-t", "\(options.threads)", "--no-ppl"]
        emit(.log("$ llama-imatrix \(args.joined(separator: " "))"))
        let emit = self.emit
        var total = 24.0
        let totalBox = Box(total)
        let r = try await ProcessRunner.run(tool, args: args) { line, _ in
            if let n = line.firstMatch(#"computing over (\d+) chunks"#), let v = Double(n) { totalBox.value = v }
            if let c = line.lastMatch(#"\[(\d+)\]"#), let i = Double(c) {
                emit(.prep(title: "Computing the importance matrix", fraction: min(1, i / max(1, totalBox.value))))
            }
        }
        total = totalBox.value
        _ = total
        guard r.exitCode == 0, fm.fileExists(atPath: out.path) else {
            emit(.log("Importance matrix failed; continuing without it.\n" + r.combined.split(separator: "\n").suffix(3).joined(separator: "\n")))
            throw QAIError("The importance matrix could not be computed. Turn off “Importance matrix” in Options and try again.")
        }
        return out
    }

    private func convertToGGUF(python: MLXRuntime) async throws -> SourceModel {
        guard python.hasTorch else {
            throw QAIError("Converting a Safetensors folder to GGUF needs PyTorch in the Python runtime. Choose MLX as the output format instead, or point Settings → Engines at a Python that has torch installed.")
        }
        guard let script = Engines.convertScript else { throw QAIError("The GGUF converter is missing from this copy of Quantize AI.") }
        let dst = outDir.appendingPathComponent("\(baseName)-F16.gguf")
        if fm.fileExists(atPath: dst.path), GGUFFile.isGGUF(dst) {
            emit(.log("Reusing existing F16 conversion."))
            return try ModelInspector.inspect(dst)
        }
        emit(.phase("Converting to GGUF"))
        emit(.prep(title: "Converting Safetensors to a full-precision GGUF", fraction: nil))
        let args = [script.path, source.url.path, "--outfile", dst.path, "--outtype", "f16"]
        emit(.log("$ python convert_hf_to_gguf.py \(args.dropFirst().joined(separator: " "))"))
        let emit = self.emit
        let r = try await ProcessRunner.run(python.python, args: args) { line, _ in
            if line.contains("ERROR") || line.contains("Writing") || line.contains("Model successfully") { emit(.log(line)) }
        }
        guard r.exitCode == 0, fm.fileExists(atPath: dst.path) else {
            throw QAIError("GGUF conversion failed.\n" + r.combined.split(separator: "\n").suffix(4).joined(separator: "\n"))
        }
        return try ModelInspector.inspect(dst)
    }

    // MARK: MLX

    private func quantizeMLX(python: MLXRuntime, step: LadderStep, dst: URL) async throws -> Double? {
        guard let script = Engines.mlxScript else { throw QAIError("The MLX sidecar script is missing from this copy of Quantize AI.") }
        let partial = dst.deletingLastPathComponent().appendingPathComponent(dst.lastPathComponent + ".partial", isDirectory: true)
        try? fm.removeItem(at: partial)
        var spec: [String: Any] = ["label": step.label, "bits": step.mlxBits ?? 4, "group_size": step.groupSize ?? 64]
        if let r = step.mlxRecipe { spec["recipe"] = r }
        if !step.overrides.isEmpty { spec["overrides"] = step.overrides.map { ["pattern": $0.pattern, "bits": Int($0.type) ?? 8] } }
        let specJSON = String(data: try JSONSerialization.data(withJSONObject: spec), encoding: .utf8)!
        let args = [script.path, "quantize", "--src", source.url.path, "--dst", partial.path, "--spec", specJSON]
        emit(.log("$ python qai_mlx.py quantize --src \(source.url.lastPathComponent) --spec \(specJSON)"))
        let label = step.label
        let emit = self.emit
        let expected = Double(step.estimatedBytes(for: source))
        let bpwBox = Box<Double?>(nil)
        let errBox = Box<String?>(nil)
        let poll = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                let written = Double(Disk.size(of: partial))
                if written > 0 { emit(.stepProgress(label, 0.22 + 0.48 * min(1, written / max(1, expected)), "Writing quantized weights · \(Fmt.bytes(Int64(written)))")) }
            }
        }
        defer { poll.cancel() }
        let r = try await ProcessRunner.run(python.python, args: args) { line, isErr in
            guard line.hasPrefix("QAI "), let d = line.dropFirst(4).data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                if isErr, line.contains("Error") || line.contains("error") { emit(.log(line)) }
                return
            }
            switch obj["event"] as? String {
            case "progress": emit(.stepProgress(label, (obj["fraction"] as? Double) ?? 0, (obj["note"] as? String) ?? ""))
            case "done": bpwBox.value = obj["bpw"] as? Double
            case "error": errBox.value = obj["message"] as? String
            case "log": emit(.log((obj["message"] as? String) ?? ""))
            default: break
            }
        }
        guard r.exitCode == 0, fm.fileExists(atPath: partial.appendingPathComponent("config.json").path) else {
            try? fm.removeItem(at: partial)
            throw QAIError(errBox.value ?? ("MLX quantization failed.\n" + r.stderr.split(separator: "\n").suffix(3).joined(separator: "\n")))
        }
        try? fm.removeItem(at: dst)
        try fm.moveItem(at: partial, to: dst)
        return bpwBox.value
    }

    // MARK: Quality measurement

    private struct Quality { var ppl: Double?; var kld: Double?; var top1: Double? }

    private func measure(model: URL, calibration: URL, refIn: URL?, refOut: URL?, mlx: MLXRuntime?, tools: LlamaTools?, title: String?, stepLabel: String? = nil) async throws -> Quality {
        let emit = self.emit
        if options.targetFormat == .gguf {
            guard let tool = tools?.perplexity else { throw QAIError("llama-perplexity is unavailable.") }
            var args = ["-m", model.path, "-c", "256", "-b", "256", "-ngl", "999", "-t", "\(options.threads)"]
            if let refOut { args += ["-f", calibration.path, "--chunks", "\(options.evalChunks)", "--kl-divergence-base", refOut.path] }
            if let refIn { args += ["--kl-divergence-base", refIn.path, "--kl-divergence"] }
            let chunks = Double(options.evalChunks)
            let r = try await ProcessRunner.run(tool, args: args) { line, _ in
                if let title, let c = line.lastMatch(#"\[(\d+)\]"#), let i = Double(c) { emit(.prep(title: title, fraction: min(1, i / chunks))) }
                if let stepLabel, let c = line.firstMatch(#"^\s*(\d+)\s+[\d.]+\s"#), let i = Double(c) {
                    emit(.stepProgress(stepLabel, 0.72 + 0.12 * min(1, i / chunks), "Measuring fidelity · chunk \(Int(i)) of \(Int(chunks))"))
                }
            }
            let text = r.combined
            guard r.exitCode == 0 else { throw QAIError(String(text.split(separator: "\n").suffix(3).joined(separator: "\n"))) }
            var q = Quality()
            if refIn != nil {
                q.ppl = text.lastMatch(#"Mean PPL\(Q\)\s*:\s*([\d.]+)"#).flatMap(Double.init)
                q.kld = text.lastMatch(#"Mean\s+KLD:\s*(-?[\d.eE+-]+)"#).flatMap(Double.init)
                q.top1 = text.lastMatch(#"Same top p:\s*([\d.]+)"#).flatMap(Double.init)
            } else {
                q.ppl = text.lastMatch(#"Final estimate: PPL = ([\d.]+)"#).flatMap(Double.init)
            }
            return q
        }
        guard let mlx, let script = Engines.mlxScript else { throw QAIError("The MLX runtime is unavailable.") }
        var args = [script.path, "eval", "--model", model.path, "--calib", calibration.path, "--seqs", "\(options.evalChunks)", "--seq-len", "128"]
        if let refIn { args += ["--ref-in", refIn.path] }
        if let refOut { args += ["--ref-out", refOut.path] }
        let box = Box<[String: Any]?>(nil)
        let r = try await ProcessRunner.run(mlx.python, args: args) { line, _ in
            guard line.hasPrefix("QAI "), let d = line.dropFirst(4).data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            if obj["event"] as? String == "metrics" { box.value = obj }
            if obj["event"] as? String == "progress", let f = obj["fraction"] as? Double {
                if let title { emit(.prep(title: title, fraction: f)) }
                if let stepLabel { emit(.stepProgress(stepLabel, 0.72 + 0.12 * f, "Measuring fidelity")) }
            }
        }
        guard r.exitCode == 0, let obj = box.value else {
            throw QAIError(String(r.stderr.split(separator: "\n").suffix(3).joined(separator: "\n")))
        }
        return Quality(ppl: obj["ppl"] as? Double, kld: obj["kld"] as? Double, top1: obj["top1"] as? Double)
    }

    private func runProbes(model: URL, format: ModelFormat) async throws -> (answers: [ProbeAnswer], tps: Double?) {
        let server = ModelServer(modelURL: model, format: format, options: .init(contextSize: 4096))
        try await server.start()
        defer { server.stop() }
        var answers: [ProbeAnswer] = []
        var speeds: [Double] = []
        for p in options.probes {
            try Task.checkCancellation()
            let r = try await ChatClient.complete(server: server, messages: [ChatMessage(role: "user", content: p.prompt)], params: ChatParams(temperature: 0, topP: 1, maxTokens: 700, seed: 7))
            answers.append(ProbeAnswer(category: p.category, prompt: p.prompt, answer: r.text, tokensPerSecond: r.tokensPerSecond))
            if let s = r.tokensPerSecond { speeds.append(s) }
        }
        return (answers, speeds.isEmpty ? nil : speeds.reduce(0, +) / Double(speeds.count))
    }

    private func judge(ai: AIClient, step: LadderStep, metrics: StepMetrics, reference: StepMetrics?, history: [(String, StepMetrics)], canRetry: Bool) async -> AIJudgement? {
        do {
            let reply = try await ai.complete(system: AIPrompts.system, prompt: AIPrompts.judge(model: source, step: step, metrics: metrics, reference: reference, history: history, budgetGB: options.budgetGB, canRetry: canRetry))
            var j = try JSONExtract.decode(AIJudgement.self, from: reply)
            j.verdict = j.verdict?.lowercased()
            if let s = j.score { j.score = min(100, max(0, s)) }
            return j
        } catch {
            emit(.log("AI review unavailable for \(step.label): \(error.localizedDescription)"))
            return nil
        }
    }

    // MARK: Calibration + report

    private func prepareCalibration() async throws -> URL {
        var text = ""
        if let custom = options.calibrationFile, let s = try? String(contentsOf: custom, encoding: .utf8) { text = s }
        if options.aiCalibration, let ai {
            emit(.phase("Writing calibration text"))
            emit(.prep(title: "\(ai.config.kind.title) is writing calibration text for this model", fraction: nil))
            if let s = try? await ai.complete(system: "You write realistic, varied text samples.", prompt: AIPrompts.calibration(model: source, focus: options.goal)) {
                text += "\n\n" + s
                emit(.ai("Calibration text tailored to this model was added (\(s.split(separator: " ").count) words)."))
            }
        }
        if text.split(separator: " ").count < 6000, let b = Engines.bundledCalibration, let s = try? String(contentsOf: b, encoding: .utf8) {
            text += "\n\n" + s
        }
        guard text.split(separator: " ").count > 300 else { throw QAIError("The calibration text is missing or too short.") }
        let url = workDir.appendingPathComponent("calibration.txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func writeReport(_ report: RunReport) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(report) { try? d.write(to: outDir.appendingPathComponent("quantize-report.json")) }
        var md = "# \(report.modelName) — quantization report\n\n"
        md += "Source: `\(report.sourcePath)`\n\n"
        if let h = report.headline { md += "**\(h)**\n\n" }
        if let r = report.reasoning { md += "\(r)\n\n" }
        for t in report.tips { md += "- \(t)\n" }
        md += "\n| Step | Size | bpw | Fit | Same top token | KL divergence | Perplexity | Speed | AI score |\n|---|---|---|---|---|---|---|---|---|\n"
        func row(_ label: String, _ m: StepMetrics) -> String {
            func f(_ v: Double?, _ fmt: String) -> String { v.map { String(format: fmt, $0) } ?? "—" }
            return "| \(label) | \(Fmt.bytes(m.sizeBytes)) | \(String(format: "%.2f", m.bpw)) | \(m.fit?.title ?? "—") | \(f(m.top1, "%.1f%%")) | \(f(m.kld, "%.5f")) | \(f(m.perplexity, "%.3f")) | \(f(m.tokensPerSecond, "%.0f tok/s")) | \(f(m.aiScore, "%.0f")) |\n"
        }
        if let ref = report.reference, !report.results.contains(where: { $0.step.label == report.referenceLabel }) { md += row("\(report.referenceLabel ?? "Original") (reference)", ref) }
        for r in report.results {
            if let m = r.metrics { md += row(r.step.label + (r.step.label == report.recommended ? " ★" : ""), m) }
            else if r.state != .skipped || r.note != nil { md += "| \(r.step.label) | \(r.state.rawValue)\(r.note.map { ": \($0)" } ?? "") | | | | | | | |\n" }
        }
        md += "\nGenerated by Quantize AI" + (report.provider.map { " with \($0)" } ?? "") + ".\n"
        try? md.write(to: outDir.appendingPathComponent("REPORT.md"), atomically: true, encoding: .utf8)
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
