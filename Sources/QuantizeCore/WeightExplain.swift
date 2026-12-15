import Foundation

// MARK: - Asking an AI about a model's weights
//
// Any connected AI can answer questions about any model on this Mac. It is given measuring tools (Resources/qai_explain.py)
// instead of being asked to guess: every result it receives carries an evidence number, it has to cite those numbers, and the
// app checks the citations itself. Nothing here can change a model.

public struct WeightEvidence: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var tool: String
    public var args: String
    public var result: String
    public init(id: Int, tool: String, args: String, result: String) { self.id = id; self.tool = tool; self.args = args; self.result = result }
}

public struct WeightAnswer: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var question: String
    public var answer: String
    public var by: String
    public var evidence: [WeightEvidence]
    /// What the app found when it checked the answer against the measurements. Empty means nothing to flag.
    public var warnings: [String]
}

public enum WeightExplainer {
    private final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [WeightEvidence]
        init(_ items: [WeightEvidence]) { self.items = items }
        var all: [WeightEvidence] { lock.withLock { items } }
        func add(_ tool: String, _ args: String, _ result: String) -> Int {
            lock.withLock { let n = (items.last?.id ?? 0) + 1; items.append(WeightEvidence(id: n, tool: tool, args: args, result: result)); return n }
        }
    }

    /// Checks an answer against what was measured. The AI never grades itself.
    public static func check(_ answer: String, _ evidence: [WeightEvidence]) -> [String] {
        func numbers(_ pattern: String, _ text: String) -> [Int] {
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
            return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).flatMap { Int(text[$0]) } }
        }
        var out: [String] = []
        // Only the brackets are a citation; "[E1, E3]" and "[E1][E3]" both count.
        let brackets = (try? NSRegularExpression(pattern: #"\[[^\]\[]*E\d+[^\]\[]*\]"#)).map { re in
            re.matches(in: answer, range: NSRange(answer.startIndex..., in: answer)).compactMap { Range($0.range, in: answer).map { String(answer[$0]) } }.joined(separator: " ")
        } ?? ""
        let cited = Set(numbers(#"E(\d+)"#, brackets)), real = Set(evidence.map(\.id))
        if evidence.isEmpty { out.append("Nothing was measured for this answer. Treat it as general knowledge, not as a fact about this model.") }
        else if cited.isEmpty { out.append("The answer cites none of the \(evidence.count) measurements, so it is not tied to them.") }
        let invented = cited.subtracting(real).sorted()
        if !invented.isEmpty { out.append("It cites evidence that does not exist: " + invented.map { "E\($0)" }.joined(separator: ", ") + ".") }
        let seen = Set(numbers(#"(\d+)"#, evidence.map { $0.args + " " + $0.result }.joined(separator: "\n")))
        let unseen = Set(numbers(#"\bneurons?\s*#?(\d+)"#, answer)).subtracting(seen).sorted()
        if !unseen.isEmpty { out.append("It names neurons that were never measured: " + unseen.map(String.init).joined(separator: ", ") + ".") }
        return out
    }

    /// The measuring tools. `canRun` is false for GGUF files, whose weights can be read but not run part by part here.
    public static func tools(model: SourceModel, customPython: String? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) -> [AgentTool] {
        let canRun = model.format != .gguf
        func probe(_ command: String, _ args: [String]) async throws -> String {
            var o = try await LabEngine.run([command, "--model", model.url.path] + args, script: "qai_explain.py", customPython: customPython, onProgress: onProgress)
            o["event"] = nil
            return String(decoding: try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        }
        func s(_ a: [String: Any], _ k: String) -> String? { (a[k] as? String) ?? (a[k] as? NSNumber)?.stringValue }
        func flags(_ a: [String: Any], _ keys: [String]) -> [String] { keys.flatMap { k in s(a, k).map { ["--\(k)", $0] } ?? [] } }
        func prompts(_ a: [String: Any]) -> [String] { ((a["prompts"] as? [String]) ?? (a["prompt"] as? String).map { [$0] } ?? []).prefix(6).flatMap { ["--prompt", $0] } }
        let expert = ", \"expert\": <only for mixture-of-experts blocks>"

        var t = [
            AgentTool(name: "tensors", summary: "List tensors whose name contains some text, with shape, spread (std), typical size, largest value and share of zeros.", args: #"{"contains": "<e.g. .3. or down_proj>"}"#) { a in
                let want = s(a, "contains") ?? ""
                let rows = try await LabEngine.stats(model: model.url, customPython: customPython).filter { want.isEmpty || $0.name.contains(want) }
                guard !rows.isEmpty else { return "No tensor name contains “\(want)”. Names look like: " + model.tensors.prefix(6).map(\.name).joined(separator: ", ") }
                func f(_ v: Double?) -> String { v.map { String(format: "%.4g", $0) } ?? "?" }
                return "\(rows.count) tensors. " + rows.prefix(24).map { "\($0.name) \($0.shape) \($0.type) std \(f($0.std)) typical \(f($0.absmean)) largest \(f($0.absmax)) zeros \(f($0.sparsity))" }.joined(separator: "\n")
            },
            AgentTool(name: "window", summary: "Read the actual numbers in a small window of one tensor (at most 16×16 is useful).", args: "{\"tensor\": \"<exact name>\", \"rows\": \"0:12\", \"cols\": \"0:12\"\(expert)}") { a in
                try await probe("window", flags(a, ["tensor", "rows", "cols", "expert"]))
            },
            AgentTool(name: "neuron", summary: "Read one MLP neuron's weights as words: the tokens it pushes the model toward and away from, compared with a random direction.", args: "{\"layer\": number, \"index\": number\(expert)}") { a in
                try await probe("neuron", flags(a, ["layer", "index", "expert"]))
            },
            AgentTool(name: "token", summary: "Find the neurons whose weights push hardest for or against saying a word. A mixture-of-experts model needs a layer.", args: "{\"word\": \"Paris\", \"layer\": <optional number>}") { a in
                try await probe("token", flags(a, ["word", "layer", "expert"]))
            },
        ]
        if canRun {
            t += [
                AgentTool(name: "activity", summary: "Run sample text and show what excites one neuron or attention head the most.", args: #"{"kind": "neuron|head", "layer": number, "index": number, "prompts": ["<optional extra text>"]}"#) { a in
                    guard let c = Engines.bundledCalibration else { throw QAIError("The sample text is missing from this copy of Quantize AI.") }
                    return try await probe("activity", flags(a, ["kind", "layer", "index"]) + prompts(a) + ["--calib", c.path])
                },
                AgentTool(name: "ablate", summary: "Switch one part off and measure what changes in the next-token prediction, beside switching off random parts of the same kind. This is the test of what a part DOES.", args: #"{"kind": "neuron|head|mlp|attention|block", "layer": number, "index": number, "prompts": ["<prompt>", …], "word": "<optional word whose probability to watch>"}"#) { a in
                    try await probe("ablate", flags(a, ["kind", "layer", "index", "word"]) + prompts(a))
                },
                AgentTool(name: "trace", summary: "For one prompt, switch off each block's attention and MLP in turn and show how much each one mattered.", args: #"{"prompt": "<prompt>"}"#) { a in
                    try await probe("trace", prompts(a))
                },
            ]
        }
        return t
    }

    /// Answers one question. `selected` is the tensor the user is looking at; `earlier` keeps a conversation going.
    public static func ask(ai: AIClient, model: SourceModel, question: String, selected: String? = nil, earlier: [WeightAnswer] = [], maxSteps: Int = 12, customPython: String? = nil, onStep: @escaping @Sendable (AgentStep) -> Void = { _ in }, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> WeightAnswer {
        let ledger = Ledger(earlier.last?.evidence ?? [])
        let before = ledger.all.count
        let tools = tools(model: model, customPython: customPython, onProgress: onProgress).map { t in
            AgentTool(name: t.name, summary: t.summary, args: t.args) { a in
                let box = (try? JSONSerialization.data(withJSONObject: a, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                let r = String(try await t.run(a).prefix(2300))
                return "[E\(ledger.add(t.name, box, r))] " + r
            }
        }
        let role = """
        You answer questions about the weights of one neural network on this Mac by measuring it. You cannot change it.

        HOW TO WORK
        - Measure before you claim. Each tool result starts with an evidence number such as [E3]; cite it in your answer, right after the claim it supports.
        - Word lists from `neuron` and `token` only say what the stored weights line up with. \(model.format == .gguf ? "This file is GGUF, so parts cannot be switched off here: say plainly that what a part does when the model runs is untested." : "Only `ablate` and `trace` show what a part does when the model runs, so test any claim about what a part does with `ablate` before making it, on several prompts: some that contain the words the part lines up with and ask the model to say them, and some unrelated. A part that was quiet on the test prompts has not been tested: an INCONCLUSIVE result never supports “it does nothing”. A part can also work against the words it lines up with, so read the direction of the change.")
        - If a result says it is no stronger than random, report that. “This part has no single clear job” is often the true answer: most weights share many jobs, and one single weight almost never has a meaning of its own.
        - Keep measured facts apart from your interpretation, and mark interpretation as such. Never invent a number, neuron or evidence mark.
        - Write the final answer for a curious person who is not a specialist: short, plain, the direct answer first. 4 to 7 tool calls are usually enough.
        """
        var context = model.plannerCard + "\nBlocks are numbered 0 to \(max(0, model.layerCount - 1)). Example tensor names: " + model.tensors.prefix(12).map(\.name).joined(separator: ", ")
        if let selected { context += "\nThe user is looking at this tensor now: \(selected)" }
        for e in earlier.suffix(3) { context += "\n\nEARLIER QUESTION: \(e.question)\nEARLIER ANSWER: \(e.answer.prefix(1500))" }
        if let last = earlier.last, !last.evidence.isEmpty { context += "\n\nEARLIER EVIDENCE (still citable)\n" + last.evidence.suffix(6).map { "[E\($0.id)] \($0.tool) \($0.args): \($0.result.prefix(500))" }.joined(separator: "\n") }

        let text = try await Tracer.span("Ask about weights: " + String(question.prefix(60)), kind: .run, input: question, output: { $0 }) {
            try await AgentRunner.runUntraced(ai: ai, goal: question, tools: tools, context: context, maxSteps: maxSteps, role: role, onStep: onStep)
        }
        let all = ledger.all
        var warnings = check(text, all)
        if all.count == before, !earlier.isEmpty, warnings.isEmpty { warnings.append("This follow-up reused earlier measurements; nothing new was measured.") }
        return WeightAnswer(question: question, answer: text, by: ai.name, evidence: all, warnings: warnings)
    }
}
