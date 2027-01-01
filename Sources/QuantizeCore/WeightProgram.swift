import Foundation

// MARK: - Weight-space programming
//
// The connected AI changes a model by reasoning about its weights and writing direct edits, with no gradient descent,
// no training data and no loss function. From a plain-English goal it writes behaviour tests; it reads a dossier of the
// model (architecture, per-block weight norms, and the neurons and attention heads whose activity differs between prompts
// that involve the goal and control prompts); it may look at the actual numbers in any small window of a matrix; then it
// writes a "weight program" (scale these neurons, mute these heads, set these values). Each program is applied to a copy
// and measured. A program is kept only if the goal's tests improve while control behaviour holds up.

public struct WSPTest: Codable, Hashable, Sendable {
    public var prompt: String
    public var mustContain: [String]
    public var mustNotContain: [String]
    // JSONExtract converts snake_case keys, so "must_contain" arrives as mustContain.
    enum CodingKeys: String, CodingKey { case prompt, mustContain, mustNotContain }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        prompt = try c.decode(String.self, forKey: .prompt)
        func list(_ k: CodingKeys) -> [String] { (try? c.decode([String].self, forKey: k)) ?? (try? c.decode(String.self, forKey: k)).map { [$0] } ?? [] }
        mustContain = list(.mustContain); mustNotContain = list(.mustNotContain)
    }
    public init(prompt: String, mustContain: [String], mustNotContain: [String]) { self.prompt = prompt; self.mustContain = mustContain; self.mustNotContain = mustNotContain }

    public func passes(_ reply: String) -> Bool {
        let r = reply.lowercased()
        return mustContain.allSatisfy { r.contains($0.lowercased()) } && !mustNotContain.contains { r.contains($0.lowercased()) }
    }
}

public struct WSPRound: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { round }
    public var round: Int
    public var why: String
    public var ops: [String]
    public var score: Double
    public var control: Double
    public var kept: Bool
}

public struct WSPRun: Codable, Sendable {
    public var goal: String
    public var model: String
    public var baseline: Double
    public var baselineControl: Double
    public var best: Double
    public var bestControl: Double
    public var rounds: [WSPRound] = []
    public var outputPath: String?
}

public enum WeightProgrammer {
    struct Plan: Decodable {
        var conceptPrompts: [String]; var neutralPrompts: [String]; var tests: [WSPTest]; var controlTests: [WSPTest]
    }
    struct Step: Decodable {
        var why: String?
        var inspect: [Look]?
        var ops: [[String: AnyCodable]]?
        struct Look: Decodable { var tensor: String; var rows: String?; var cols: String? }
    }

    static func script() throws -> URL {
        guard let s = Engines.resources?.appendingPathComponent("qai_wsp.py"), FileManager.default.fileExists(atPath: s.path) else { throw QAIError("The weight-programming engine is missing from this copy of Quantize AI.") }
        return s
    }

    /// Runs the sidecar and returns its final JSON event of the given kind.
    static func sidecar(_ python: URL, _ args: [String], want: String, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> [String: Any] {
        let result = Box<[String: Any]?>(nil), failure = Box<String?>(nil)
        let r = try await ProcessRunner.run(python, args: [try script().path] + args, env: ToolLocator.environment(extra: ["PYTHONUNBUFFERED": "1"])) { line, _ in
            guard line.hasPrefix("QAI "), let o = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(4).utf8)) as? [String: Any] else { return }
            switch o["event"] as? String {
            case want: result.value = o
            case "progress": emit(.progress((o["fraction"] as? NSNumber)?.doubleValue, o["note"] as? String ?? ""))
            case "skipped": emit(.log("Skipped an edit: \(o["reason"] as? String ?? "")"))
            case "error": failure.value = o["message"] as? String
            default: break
            }
        }
        if let o = result.value { return o }
        throw QAIError(failure.value ?? "The weight engine stopped (exit \(r.exitCode)). " + r.combined.suffix(300))
    }

    /// Fraction of tests passed (0–100) and the replies, greedy decoding.
    static func measure(model: URL, tests: [WSPTest], maxTokens: Int, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> (Double, [String]) {
        let server = ModelServer(modelURL: model, format: .mlx, options: .init(contextSize: 4096))
        try await server.start()
        defer { server.stop() }
        var replies: [String] = [], passed = 0
        for (i, t) in tests.enumerated() {
            try Task.checkCancellation()
            emit(.progress(Double(i) / Double(max(1, tests.count)), "Checking behaviour \(i + 1) of \(tests.count)"))
            let r = try await ChatClient.complete(server: server, messages: [ChatMessage(role: "user", content: t.prompt)], params: ChatParams(temperature: 0, topP: 1, maxTokens: maxTokens, seed: 3)).text
            replies.append(r)
            if t.passes(r) { passed += 1 }
        }
        return (tests.isEmpty ? 0 : Double(passed) / Double(tests.count) * 100, replies)
    }

    static func compactDossier(_ d: [String: Any]) -> String {
        var lines: [String] = []
        lines.append("Architecture: \(d["model_type"] ?? "?"), \(d["layers"] ?? "?") blocks, hidden size \(d["hidden"] ?? "?"), MLP width \(d["intermediate"] ?? "?"), \(d["heads"] ?? "?") attention heads of size \(d["head_dim"] ?? "?"), tied embeddings: \(d["tied_embeddings"] ?? "?").")
        if let norms = d["norms"] as? [[String: Any]] {
            lines.append("Weight norms per block (Frobenius):")
            for n in norms { lines.append("  block \(n["layer"] ?? ""): " + ["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"].compactMap { k in (n[k] as? NSNumber).map { "\(k) \($0)" } }.joined(separator: ", ")) }
        }
        if let c = d["contrast"] as? [[String: Any]], !c.isEmpty {
            lines.append("Activity contrast, goal-related prompts minus neutral prompts (blocks ranked by how much their MLP activity shifts):")
            let ranked = c.sorted { (($0["mlp_shift"] as? NSNumber)?.doubleValue ?? 0) > (($1["mlp_shift"] as? NSNumber)?.doubleValue ?? 0) }
            for e in ranked.prefix(10) {
                let neurons = (e["top_neurons"] as? [[String: Any]] ?? []).map { "#\($0["neuron"] ?? "")(Δ\($0["diff"] ?? ""), goal \($0["behaviour_mean"] ?? ""), neutral \($0["control_mean"] ?? ""))" }.joined(separator: " ")
                let heads = (e["top_heads"] as? [[String: Any]] ?? []).map { "h\($0["head"] ?? "")(\($0["shift"] ?? ""))" }.joined(separator: " ")
                lines.append("  block \(e["layer"] ?? ""): shift \(e["mlp_shift"] ?? "") · neurons \(neurons) · heads \(heads)")
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func run(ai: AIClient, model: SourceModel, goal: String, rounds: Int, outputRoot: URL, customPython: String? = nil, sweep: Bool = true, findings: String = "", emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> WSPRun {
        try await Tracer.span("Weight program: " + String(goal.prefix(60)), kind: .run, input: goal, output: { String(format: "goal %.0f%% → %.0f%%", $0.baseline, $0.best) }) {
            try await runUntraced(ai: ai, model: model, goal: goal, rounds: rounds, outputRoot: outputRoot, customPython: customPython, sweep: sweep, findings: findings, emit: emit)
        }
    }

    static func runUntraced(ai: AIClient, model: SourceModel, goal: String, rounds: Int, outputRoot: URL, customPython: String?, sweep: Bool, findings: String, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> WSPRun {
        guard model.format != .gguf else { throw QAIError("Weight programming edits MLX or Safetensors models. Find the MLX version in Discover, program it, then quantize the result.") }
        guard let rt = await Engines.detectMLX(customPython: customPython) else { throw QAIError("Weight programming needs the MLX runtime. Open Settings → Engines to install it.") }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("qai-wsp-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // 1. Tests from the plain-English goal.
        emit(.stage("\(ai.config.kind.title) is turning the goal into behaviour tests"))
        let planPrompt = """
        A small local language model will be changed by editing its weights directly (no training). GOAL, in the user's words:
        \(goal)

        Write what is needed to measure and locate this:
        - "concept_prompts": 6 to 10 user prompts where the goal's behaviour should show.
        - "neutral_prompts": the same number of prompts of the same form that do not involve it (for contrast).
        - "tests": 8 to 12 checks of the goal: a prompt, "must_contain" (strings the reply must include) and "must_not_contain" (strings it must not include). Case-insensitive substring checks on replies of up to about 120 tokens, so keep the strings short and unambiguous.
        - "control_tests": 6 checks of unrelated, ordinary abilities that must keep working (simple facts, arithmetic, a tiny bit of code).
        Reply with JSON only: {"concept_prompts": [...], "neutral_prompts": [...], "tests": [{"prompt": "", "must_contain": [], "must_not_contain": []}], "control_tests": [...]}
        """
        var plan: Plan?, why = ""
        for _ in 0..<3 where plan == nil {
            do { plan = try JSONExtract.decode(Plan.self, from: try await ai.complete(system: AIPrompts.system, prompt: planPrompt)) }
            catch is CancellationError { throw CancellationError() }
            catch { why = error.localizedDescription }
        }
        guard let plan, !plan.tests.isEmpty else { throw QAIError("\(ai.config.kind.title) could not turn the goal into tests. \(why)") }
        emit(.log("Goal tests: \(plan.tests.count) · control tests: \(plan.controlTests.count)"))

        // 2. Where things stand.
        emit(.stage("Measuring the model as it is"))
        let (base, baseReplies) = try await measure(model: model.url, tests: plan.tests, maxTokens: 160, emit: emit)
        let (baseControl, _) = try await measure(model: model.url, tests: plan.controlTests, maxTokens: 160, emit: emit)
        emit(.ai(String(format: "Before editing: %.0f%% of the goal's tests pass, %.0f%% of control tests.", base, baseControl)))

        // 3. The dossier: weights and contrasting activity.
        emit(.stage("Reading the weights and comparing activity"))
        let pos = work.appendingPathComponent("pos.json"), neg = work.appendingPathComponent("neg.json")
        try JSONSerialization.data(withJSONObject: plan.conceptPrompts).write(to: pos)
        try JSONSerialization.data(withJSONObject: plan.neutralPrompts).write(to: neg)
        let dossier = compactDossier(try await sidecar(rt.python, ["dossier", "--model", model.url.path, "--pos", pos.path, "--neg", neg.path, "--top", "8"], want: "dossier", emit: emit))

        var run = WSPRun(goal: goal, model: model.name, baseline: base, baselineControl: baseControl, best: base, bestControl: baseControl)
        var bestDir: URL?
        var history: [String] = []
        let failing = zip(plan.tests, baseReplies).filter { !$0.0.passes($0.1) }.prefix(4).map { "PROMPT: \($0.0.prompt)\nMUST CONTAIN: \($0.0.mustContain) · MUST NOT: \($0.0.mustNotContain)\nREPLY: \(String($0.1.prefix(300)))" }.joined(separator: "\n\n")

        for round in 1...max(1, rounds) {
            try Task.checkCancellation()
            emit(.stage("Round \(round) of \(rounds) · \(ai.config.kind.title) writes a weight program"))
            var looked: [String] = []
            var step: Step?
            for attempt in 0..<3 {
                let prompt = """
                You are programming a neural network directly in weight space: no gradient descent, no training data. Reason from the evidence below and write precise edits.

                GOAL: \(goal)
                NOW: \(String(format: "%.0f%%", run.best)) of goal tests pass; control tests \(String(format: "%.0f%%", run.bestControl)) (must not fall by more than 10 points).

                MODEL DOSSIER
                \(dossier)

                \(findings.isEmpty ? "" : "MEASURED EARLIER, WHILE ANSWERING THE USER'S QUESTIONS ABOUT THIS MODEL\n\(findings)\n")
                FAILING GOAL TESTS (before editing)
                \(failing)
                \(history.isEmpty ? "" : "\nEARLIER PROGRAMS AND THEIR RESULTS\n" + history.joined(separator: "\n"))
                \(looked.isEmpty ? "" : "\nWEIGHT VALUES YOU ASKED TO SEE\n" + looked.joined(separator: "\n"))

                Operations (tensors are named like model.layers.12.mlp.down_proj; weights are [out, in]):
                - {"op": "scale_neurons", "layer": L, "neurons": [n...], "factor": f}   scales MLP neurons' output (0 mutes, >1 amplifies, <0 inverts)
                - {"op": "scale_heads", "layer": L, "heads": [h...], "factor": f}       scales attention heads' output
                - {"op": "scale_rows" | "scale_cols", "tensor": "...", "index": [i...], "factor": f}
                - {"op": "set_values", "tensor": "...", "values": [[row, col, value], ...]}
                - {"op": "scale_tensor", "tensor": "...", "factor": f}
                - {"op": "scale_token_rows", "words": ["..."], "factor": f}            scales the output rows of the tokens that start these words (how strongly the model is drawn to say them)
                Prefer small, targeted edits grounded in the contrast data. Change one idea per round so its effect can be read.
                \(attempt < 2 ? "You may first look at actual weight values: reply {\"inspect\": [{\"tensor\": \"...\", \"rows\": \"0:16\", \"cols\": \"0:16\"}]} (at most 3 windows of up to 32×32)." : "Write the program now.")
                Otherwise reply with JSON only: {"why": "<one or two sentences of reasoning>", "ops": [ ... ]}
                """
                guard let s = try? JSONExtract.decode(Step.self, from: try await ai.complete(system: AIPrompts.system, prompt: prompt)) else { continue }
                if let looks = s.inspect, !looks.isEmpty, (s.ops ?? []).isEmpty, attempt < 2 {
                    for l in looks.prefix(3) {
                        if let o = try? await sidecar(rt.python, ["slice", "--model", (bestDir ?? model.url).path, "--tensor", l.tensor, "--rows", l.rows ?? "0:16", "--cols", l.cols ?? "0:16"], want: "slice", emit: emit),
                           let v = o["values"], let d = try? JSONSerialization.data(withJSONObject: v) {
                            looked.append("\(l.tensor) rows \(l.rows ?? "0:16") cols \(l.cols ?? "0:16") (full shape \(o["shape"] ?? "?")): " + String(decoding: d, as: UTF8.self))
                        } else { looked.append("\(l.tensor): could not be read") }
                    }
                    emit(.ai("Looked at \(looks.count) weight window\(looks.count == 1 ? "" : "s") before writing the program."))
                    continue
                }
                if !(s.ops ?? []).isEmpty { step = s; break }
            }
            guard let step, let ops = step.ops else { emit(.log("Round \(round): no usable program was written.")); continue }
            emit(.ai("Round \(round): " + (step.why ?? "weight program")))

            // 4. Apply to a copy of the best model so far and measure. The AI picks WHAT to edit; the harness also tries the same edit
            //    weaker and stronger, because models are good at locating an effect and poor at guessing its exact strength.
            let base = ops.map { $0.mapValues(\.value) }
            var variants: [(label: String, ops: [[String: Any]])] = [("as written", base)]
            if sweep, base.contains(where: { $0["factor"] is Double }) {
                for (label, k) in [("half strength", 0.5), ("1.5× strength", 1.5)] {
                    // Strength is the distance from 1 (no change): 0.2 at half strength is 0.6, at 1.5× it is 0 (clamped at −1).
                    variants.append((label, base.map { op in
                        var o = op
                        if let f = op["factor"] as? Double { o["factor"] = max(-1, 1 + (f - 1) * k) }
                        return o
                    }))
                }
            }
            var best: (dir: URL, applied: [String], score: Double, control: Double, replies: [String], label: String)?
            for (v, variant) in variants.enumerated() {
                let program = work.appendingPathComponent("r\(round)v\(v).json")
                try JSONSerialization.data(withJSONObject: ["ops": variant.ops]).write(to: program)
                let out = work.appendingPathComponent("r\(round)v\(v)", isDirectory: true)
                guard let o = try? await sidecar(rt.python, ["apply", "--model", (bestDir ?? model.url).path, "--program", program.path, "--out", out.path], want: "done", emit: emit) else {
                    history.append("Round \(round) (\(variant.label)): could not be applied."); continue
                }
                let (score, replies) = try await measure(model: out, tests: plan.tests, maxTokens: 160, emit: emit)
                let (control, _) = try await measure(model: out, tests: plan.controlTests, maxTokens: 160, emit: emit)
                emit(.log("Round \(round), \(variant.label): goal \(Int(score))%, control \(Int(control))%"))
                // Rank by goal score, then by control score: among equal goals the gentler side effects win.
                if best == nil || score > best!.score || (score == best!.score && control > best!.control) {
                    if let old = best?.dir { try? fm.removeItem(at: old) }
                    best = (out, o["applied"] as? [String] ?? [], score, control, replies, variant.label)
                } else { try? fm.removeItem(at: out) }
            }
            guard let b = best else { continue }
            let keep = b.score > run.best && b.control >= run.baselineControl - 10
            let applied = b.applied + (variants.count > 1 ? ["(best of \(variants.count) strengths: \(b.label))"] : [])
            run.rounds.append(WSPRound(round: round, why: step.why ?? "", ops: applied, score: b.score, control: b.control, kept: keep))
            let sample = zip(plan.tests, b.replies).filter { !$0.0.passes($0.1) }.prefix(2).map { "“\(String($0.1.prefix(140)))”" }.joined(separator: " ")
            history.append("Round \(round): \(applied.joined(separator: "; ")) → goal \(Int(b.score))%, control \(Int(b.control))% — \(keep ? "KEPT" : "rejected"). Still failing, e.g. \(sample)")
            emit(.ai(String(format: "Round %d: goal tests %.0f%%, control %.0f%% ", round, b.score, b.control) + "(\(b.label)) — \(keep ? "kept" : "rejected")."))
            if keep {
                run.best = b.score; run.bestControl = b.control
                if let old = bestDir { try? fm.removeItem(at: old) }
                bestDir = b.dir
            } else { try? fm.removeItem(at: b.dir) }
        }

        if let bestDir {
            let base = Pipeline.cleanBaseName(model)
            let final = outputRoot.appendingPathComponent("\(base)/\(base)-MLX-weight-program-\(String(UUID().uuidString.prefix(4)))", isDirectory: true)
            try fm.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: bestDir, to: final)
            if let d = try? JSONEncoder().encode(run) { try? d.write(to: final.appendingPathComponent("weight_program_run.json")) }
            run.outputPath = final.path
        }
        return run
    }
}

/// Minimal JSON value wrapper so an AI's free-form operation objects can be decoded and passed through.
public struct AnyCodable: Decodable, @unchecked Sendable {
    public let value: Any
    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if let v = try? c.decode(Bool.self) { value = v }
        else if let v = try? c.decode(Double.self) { value = v }
        else if let v = try? c.decode(String.self) { value = v }
        else if let v = try? c.decode([AnyCodable].self) { value = v.map(\.value) }
        else if let v = try? c.decode([String: AnyCodable].self) { value = v.mapValues(\.value) }
        else { value = NSNull() }
    }
}
