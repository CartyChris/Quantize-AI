import Foundation

// MARK: - Weight Lab (drives Resources/qai_lab.py)

public struct TensorStat: Decodable, Hashable, Sendable {
    public let name: String
    public let shape: [Int]
    public let type: String
    public let params: Int64
    public let mean: Double?
    public let std: Double?
    public let absmax: Double?
    public let absmean: Double?
    public let sparsity: Double?
}

public struct WeightGrid: Sendable {
    public let rows: Int
    public let cols: Int
    public let peak: Double
    public let values: [[Double]]
}

public struct WeightOp: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    /// scale | noise | prune | clip | drop_layers | dup_layers | set_meta
    public var op: String
    public var pattern: String = ""
    public var amount: Double = 1
    public var layers: [Int] = []
    public var key: String = ""
    public var value: String = ""

    public init(op: String, pattern: String = "", amount: Double = 1, layers: [Int] = [], key: String = "", value: String = "") {
        self.op = op; self.pattern = pattern; self.amount = amount; self.layers = layers; self.key = key; self.value = value
    }

    enum CodingKeys: String, CodingKey { case op, pattern, amount, layers, key, value }

    public var summary: String {
        let target = pattern.isEmpty ? "all weight matrices" : "“\(pattern)”"
        switch op {
        case "scale": return "Scale \(target) by ×" + String(format: "%.3f", amount)
        case "noise": return String(format: "Add %.1f%% Gaussian noise to ", amount * 100) + target
        case "prune": return String(format: "Zero the smallest %.0f%% of ", amount * 100) + target
        case "clip": return String(format: "Clip outliers beyond %.1fσ in ", amount) + target
        case "drop_layers": return "Remove block\(layers.count == 1 ? "" : "s") \(layers.map(String.init).joined(separator: ", "))"
        case "grow_layers": return "Add \(layers.count) neutral block\(layers.count == 1 ? "" : "s") after \(layers.map(String.init).joined(separator: ", "))"
        case "dup_layers": return "Duplicate block\(layers.count == 1 ? "" : "s") \(layers.map(String.init).joined(separator: ", "))"
        case "set_meta": return "Set \(key) = \(value)"
        default: return op
        }
    }

    var json: [String: Any] {
        switch op {
        case "scale": return ["op": op, "pattern": pattern, "factor": amount]
        case "noise": return ["op": op, "pattern": pattern, "std": amount]
        case "prune": return ["op": op, "pattern": pattern, "sparsity": amount]
        case "clip": return ["op": op, "pattern": pattern, "sigma": amount]
        case "drop_layers", "dup_layers", "grow_layers": return ["op": op, "layers": layers]
        default:
            var v: Any = value
            if let i = Int(value) { v = i } else if let d = Double(value) { v = d } else if value == "true" { v = true } else if value == "false" { v = false }
            return ["op": "set_meta", "key": key, "value": v]
        }
    }
}

public enum LabEngine {
    public static var script: URL? { Engines.resources?.appendingPathComponent("qai_lab.py") }

    /// Runs one sidecar command and returns its final event (anything other than progress/log).
    @discardableResult
    static func run(_ args: [String], script named: String = "qai_lab.py", customPython: String? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> [String: Any] {
        guard let script = Engines.resources?.appendingPathComponent(named), FileManager.default.fileExists(atPath: script.path) else { throw QAIError("The Weight Lab script is missing from this copy of Quantize AI.") }
        guard let rt = await Engines.detectMLX(customPython: customPython) else {
            throw QAIError("The Weight Lab needs the Python runtime. Open Settings → Engines and choose “Install MLX Runtime”.")
        }
        let final = Box<[String: Any]?>(nil)
        let err = Box<String?>(nil)
        let r = try await ProcessRunner.run(rt.python, args: [script.path] + args, env: ToolLocator.environment(extra: ["PYTHONUNBUFFERED": "1"])) { line, _ in
            guard line.hasPrefix("QAI "), let d = line.dropFirst(4).data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            switch obj["event"] as? String {
            case "progress": onProgress?((obj["fraction"] as? Double) ?? 0, (obj["note"] as? String) ?? "")
            case "error": err.value = obj["message"] as? String
            case "log": break
            default: final.value = obj
            }
        }
        if let e = err.value { throw QAIError(e) }
        guard r.exitCode == 0, let obj = final.value else {
            throw QAIError("The Weight Lab could not finish.\n" + r.stderr.split(separator: "\n").suffix(3).joined(separator: "\n"))
        }
        return obj
    }

    public static func stats(model: URL, customPython: String? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> [TensorStat] {
        let obj = try await run(["stats", "--model", model.path], customPython: customPython, onProgress: onProgress)
        let data = try JSONSerialization.data(withJSONObject: obj["tensors"] ?? [])
        return try JSONDecoder().decode([TensorStat].self, from: data)
    }

    public static func grid(model: URL, tensor: String, size: Int = 40, customPython: String? = nil) async throws -> WeightGrid {
        let obj = try await run(["grid", "--model", model.path, "--tensor", tensor, "--size", "\(size)"], customPython: customPython)
        let values = (obj["values"] as? [[NSNumber]])?.map { $0.map(\.doubleValue) } ?? []
        return WeightGrid(rows: (obj["rows"] as? Int) ?? values.count, cols: (obj["cols"] as? Int) ?? (values.first?.count ?? 0), peak: (obj["peak"] as? Double) ?? 1, values: values)
    }

    public static func layerScan(model: URL, customPython: String? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> [Double] {
        guard let calib = Engines.bundledCalibration else { throw QAIError("Calibration text is missing.") }
        let obj = try await run(["layerscan", "--model", model.path, "--calib", calib.path], customPython: customPython, onProgress: onProgress)
        return (obj["importance"] as? [NSNumber])?.map(\.doubleValue) ?? []
    }

    /// Changes a numeric GGUF metadata value in place (for example `llama.context_length`).
    public static func setMeta(model: URL, key: String, value: String, customPython: String? = nil) async throws {
        try await run(["setmeta", "--model", model.path, "--key", key, "--value", value], customPython: customPython)
    }

    /// Applies operations and writes a new model next to the app's other outputs. Returns its location.
    public static func edit(source: SourceModel, ops: [WeightOp], name: String, outputRoot: URL, customPython: String? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> URL {
        guard !ops.isEmpty else { throw QAIError("Add at least one operation.") }
        let fm = FileManager.default
        let base = Pipeline.cleanBaseName(source)
        let dir = outputRoot.appendingPathComponent(base, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tag = Fmt.safeName(name.isEmpty ? "edited" : name)
        let isGGUF = source.format == .gguf
        let dst = isGGUF ? dir.appendingPathComponent("\(base)-\(tag).gguf") : dir.appendingPathComponent("\(base)-MLX-\(tag)", isDirectory: true)
        let work = isGGUF ? dst.appendingPathExtension("partial") : dir.appendingPathComponent(dst.lastPathComponent + ".partial", isDirectory: true)
        try? fm.removeItem(at: work)
        let opsJSON = String(data: try JSONSerialization.data(withJSONObject: ops.map(\.json)), encoding: .utf8)!
        let obj = try await run(["edit", "--model", source.url.path, "--out", work.path, "--ops", opsJSON], customPython: customPython, onProgress: onProgress)

        // Edited GGUF tensors are written at 16-bit; fold them back to the source precision.
        if isGGUF, (obj["widened"] as? Bool) == true, source.isQuantized, let tools = Engines.llama(),
           QuantCatalog.option(source.precisionLabel, format: .gguf) != nil || ["Q4_0", "Q5_0"].contains(source.precisionLabel) {
            onProgress?(0.95, "Folding edited tensors back to \(source.precisionLabel)")
            let folded = work.appendingPathExtension("q")
            let r = try await ProcessRunner.run(tools.quantize, args: ["--allow-requantize", work.path, folded.path, source.precisionLabel])
            if r.exitCode == 0, fm.fileExists(atPath: folded.path) {
                try? fm.removeItem(at: work)
                try fm.moveItem(at: folded, to: work)
            }
        }
        try? fm.removeItem(at: dst)
        try fm.moveItem(at: work, to: dst)
        return dst
    }
}

// MARK: - Architecture Lab (Resources/qai_arch.py)

public struct SparseResult: Sendable, Equatable {
    public var output: URL
    public var totalParams: Int64
    public var activeParams: Int64
    public var bytes: Int64
    public var pplBefore: Double?
    public var pplAfter: Double?
    public var pplRaw: Double?
    public var top1: Double?
    public var tpsBefore: Double?
    public var tpsAfter: Double?
    public var experts: Int
    public var active: Int
}

public enum ArchLab {
    public static let supported: Set<String> = ["llama", "mistral", "qwen3"]

    /// Parameters used per token if the MLPs were split into `experts` groups with `active` switched on.
    public static func projectedActive(_ m: SourceModel, experts: Int, active: Int) -> Int64 {
        let mlp = m.tensors.filter { $0.role.contains("gate_proj") || $0.role.contains("up_proj") || $0.role.contains("down_proj") }.reduce(Int64(0)) { $0 + $1.params }
        return m.paramCount - Int64(Double(mlp) * (1 - Double(active) / Double(max(1, experts))))
    }

    private static func result(_ o: [String: Any], _ out: URL) -> SparseResult {
        func d(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        func i(_ k: String) -> Int64 { (o[k] as? NSNumber)?.int64Value ?? 0 }
        return SparseResult(output: out, totalParams: i("total_params"), activeParams: i("active_params"), bytes: i("bytes"), pplBefore: d("ppl_before"), pplAfter: d("ppl_after"),
                            pplRaw: d("ppl_raw"), top1: d("top1"), tpsBefore: d("tps_before"), tpsAfter: d("tps_after"), experts: Int(i("experts")), active: Int(i("active")))
    }

    private static func place(_ source: SourceModel, _ tag: String, _ root: URL) throws -> (work: URL, dst: URL) {
        let base = Pipeline.cleanBaseName(source)
        let dir = root.appendingPathComponent(base, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let need = source.paramCount * 2
        guard Disk.freeBytes(at: dir) > need + 1_000_000_000 else { throw QAIError("The converted model is written at 16-bit and needs about \(Fmt.bytes(need)) free on disk.") }
        let dst = dir.appendingPathComponent("\(base)-\(tag)", isDirectory: true)
        let work = dir.appendingPathComponent("\(base)-\(tag).partial", isDirectory: true)
        try? FileManager.default.removeItem(at: work)
        return (work, dst)
    }

    private static func commit(_ work: URL, _ dst: URL) throws {
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.moveItem(at: work, to: dst)
    }

    public static func sparsify(source: SourceModel, experts: Int, active: Int, recoverSteps: Int, calibration: URL?, outputRoot: URL, customPython: String? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> SparseResult {
        guard source.format != .gguf else { throw QAIError("This conversion works on MLX and Safetensors models. Convert the result to GGUF afterwards if you need to.") }
        guard let calib = calibration ?? Engines.bundledCalibration else { throw QAIError("Calibration text is missing.") }
        let (work, dst) = try place(source, "sparse-\(active)of\(experts)", outputRoot)
        defer { try? FileManager.default.removeItem(at: work) }
        let o = try await LabEngine.run(["sparsify", "--src", source.url.path, "--out", work.path, "--calib", calib.path, "--experts", "\(experts)", "--active", "\(active)", "--recover", "\(recoverSteps)"], script: "qai_arch.py", customPython: customPython, onProgress: onProgress)
        try commit(work, dst)
        return result(o, dst)
    }

    public static func specialists(_ parts: [(model: SourceModel, prompts: [String])], outputRoot: URL, customPython: String? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> SparseResult {
        guard let first = parts.first?.model else { throw QAIError("Choose at least two models.") }
        guard parts.allSatisfy({ $0.model.format != .gguf }) else { throw QAIError("Specialists must be MLX or Safetensors models.") }
        let (work, dst) = try place(first, "specialists\(parts.count)", outputRoot)
        defer { try? FileManager.default.removeItem(at: work) }
        let spec = try JSONSerialization.data(withJSONObject: parts.map { ["path": $0.model.url.path, "prompts": $0.prompts] as [String: Any] })
        let o = try await LabEngine.run(["specialists", "--out", work.path, "--spec", String(data: spec, encoding: .utf8)!], script: "qai_arch.py", customPython: customPython, onProgress: onProgress)
        try commit(work, dst)
        return result(o, dst)
    }
}

// MARK: - Machine profile (what the AI is told about the user's computer)

public struct MachineProfile: Codable, Equatable, Sendable {
    public var useDetected = true
    public var chip = ""
    public var ramGB: Double = 0
    public var reservedGB: Double = 0
    public var notes = ""

    public init() {}

    public var effectiveChip: String { useDetected || chip.isEmpty ? Hardware.current.chip : chip }
    public var effectiveRAM: Double { useDetected || ramGB <= 0 ? Hardware.current.ramGB.rounded() : ramGB }
    /// Memory the user is willing to give to a model.
    public var modelBudgetGB: Double { max(2, effectiveRAM - reservedGB) }

    public var promptText: String {
        var lines = ["Target machine: \(effectiveChip), \(Int(effectiveRAM)) GB unified memory" + (useDetected ? " (detected)." : " (set by the user).")]
        if reservedGB > 0 { lines.append("Keep about \(Int(reservedGB)) GB free for other apps; plan models for \(Int(modelBudgetGB)) GB.") }
        lines.append("Performance cores: \(Hardware.current.performanceCores). Free disk for outputs matters: prefer fewer, well-chosen files.")
        if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append("User notes: \(notes)") }
        return lines.joined(separator: "\n")
    }
}
