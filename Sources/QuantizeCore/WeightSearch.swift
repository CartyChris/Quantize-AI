import Foundation

// MARK: - Searching a model's weights (drives Resources/qai_search.py)
//
// One query, ranked results. By hand, or an AI turns a question into searches, reads the hits and cites them. The AI is
// sent tensor names, token strings and scores, never weights, and the app drops citations of results that do not exist.

public struct SearchHit: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var title: String
    public var snippet: String
    public var score: Double
    public var tensor: String?
    public var layer: Int?
    public var index: Int?
    public var axis: String?
    /// Raw values and coordinates, shown to the person only. Never sent to an AI.
    public var detail: String?
    public var weak: Bool?
    public init(id: String, kind: String, title: String, snippet: String, score: Double = 0, tensor: String? = nil, detail: String? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.snippet = snippet; self.score = score; self.tensor = tensor; self.detail = detail
    }
}

public struct SearchSection: Codable, Hashable, Sendable {
    public var kind: String
    public var title: String
    public var note: String
    public var weak: Bool
    public var total: Int
    public var hits: [SearchHit]
    public init(kind: String, title: String, note: String = "", weak: Bool = false, hits: [SearchHit]) {
        self.kind = kind; self.title = title; self.note = note; self.weak = weak; self.total = hits.count; self.hits = hits
    }
}

public struct SearchResult: Codable, Hashable, Sendable {
    public var query: String
    public var sections: [SearchSection]
    public var notes: [String]
    public init(query: String, sections: [SearchSection], notes: [String] = []) { self.query = query; self.sections = sections; self.notes = notes }
}

public enum SearchKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, tensors, numbers, tokens, concept, activations
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: return "Auto"
        case .tensors: return "Tensors"
        case .numbers: return "Numbers"
        case .tokens: return "Words"
        case .concept: return "Concept"
        case .activations: return "Activations"
        }
    }
}

public struct SearchAnswer: Codable, Hashable, Sendable {
    public var question: String
    public var answer: String
    public var by: String
    /// The searches the AI ran, in order.
    public var searches: [String]
    /// The hits the answer cites.
    public var cited: [SearchHit]
    public var warnings: [String]
}

public enum WeightSearch {
    public static let privacy = "Only tensor names, token strings and scores are sent to your AI, never weights."
    public static let maxRounds = 4

    public static func search(model: URL, query: String, kind: SearchKind = .auto, limit: Int = 10, customPython: String? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> SearchResult {
        let obj = try await LabEngine.run(["search", "--model", model.path, "--query=" + query, "--kind", kind.rawValue, "--limit", "\(limit)"], script: "qai_search.py", customPython: customPython, onProgress: onProgress)
        return try JSONDecoder().decode(SearchResult.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    private struct Turn: Decodable {
        struct Query: Decodable { var query: String; var kind: String? }
        var search: [Query]?
        var answer: String?
        var cite: [String]?
    }

    /// What one hit looks like to the AI: names, token strings and scores. `detail` (raw values) is left out.
    static func line(_ h: SearchHit) -> String {
        // A number hit's score can itself be a weight value, so it gets none.
        "\(h.id) [\(h.kind)] \(h.title): \(h.snippet)" + (h.kind == "number" ? "" : String(format: " (score %.3g%@)", h.score, h.weak == true ? ", weak" : ""))
    }

    static let system = """
    You find things inside the weights of one neural network by searching it, then answer the person's question. You never see the weights, only search results.
    Reply with exactly one JSON object and nothing else, either
      {"search": [{"query": "...", "kind": "auto"}]}   (up to 3 searches at once)
    or
      {"answer": "...", "cite": ["H1", "H4"]}
    Query syntax. tensors: words like attention, mlp, embedding, output, norm, plus layer:N name:x shape:N bits:N. numbers: max>x, std<x, zeros>n%, nan, outliers, value:x.
    tokens: a substring or /regex/ over the vocabulary. concept: a few ordinary words naming a topic. activations: a sentence, to see which neurons fire on it.
    Kinds: auto, tensors, numbers, tokens, concept, activations.
    Every claim about this model must cite hit ids like [H3]. A result marked weak is no better than chance: say so rather than using it. Matches are statistical associations, never stored facts. Never invent an id, name or number.
    """

    /// The AI searches up to four times, then answers citing hit ids. `complete` and `run` are injectable so it can be tested without either.
    public static func ask(question: String, by: String, modelNote: String = "",
                           complete: (_ system: String, _ prompt: String) async throws -> String,
                           run: (_ query: String, _ kind: SearchKind) async throws -> SearchResult,
                           onStep: (String) -> Void = { _ in }) async throws -> SearchAnswer {
        var hits: [String: SearchHit] = [:], order: [String] = [], searches: [String] = [], log = "", warnings: [String] = []
        var answer: String?, cite: [String] = [], reminded = false
        for round in 0...maxRounds {
            try Task.checkCancellation()
            var prompt = (modelNote.isEmpty ? "" : modelNote + "\n\n") + "QUESTION: \(question)\n"
            if !log.isEmpty { prompt += "\nSEARCH RESULTS SO FAR\n" + log }
            prompt += round == maxRounds ? "\nNo searches are left. Reply with the answer object now." : "\nSearch rounds left: \(maxRounds - round)."
            if reminded && log.isEmpty { prompt += "\nYour last reply could not be read. Reply with one JSON object and nothing else, for example {\"search\": [{\"query\": \"attention\"}]}" }
            onStep(round == 0 ? "Asking \(by) what to search for" : "\(by) is reading the results")
            let reply = try await complete(system, prompt)
            guard let turn = try? JSONExtract.decode(Turn.self, from: reply), turn.answer != nil || !(turn.search ?? []).isEmpty else {
                // Small local models often reply in a tool-call format of their own, so say once what is wanted.
                if !reminded, round < maxRounds { reminded = true; continue }
                answer = reply
                warnings.append("The AI did not reply in the expected format, so its text is shown as it came.")
                break
            }
            if let a = turn.answer { answer = a; cite = turn.cite ?? []; break }
            if round == maxRounds { break }
            for s in turn.search!.prefix(3) {
                let kind = SearchKind(rawValue: s.kind ?? "") ?? .auto
                searches.append(kind == .auto ? s.query : "\(s.query) (\(kind.title.lowercased()))")
                onStep("Searching: \(s.query)")
                log += "\nSearch “\(s.query)” (\(kind.rawValue))\n"
                do {
                    let r = try await run(s.query, kind)
                    for var section in r.sections {
                        log += "\(section.title)\(section.weak ? " — weak, no better than chance" : ""): \(section.kind == "numbers" ? "" : section.note)\n"
                        for i in section.hits.indices.prefix(8) {
                            section.hits[i].id = "H\(order.count + 1)"
                            order.append(section.hits[i].id); hits[section.hits[i].id] = section.hits[i]
                            log += line(section.hits[i]) + "\n"
                        }
                    }
                    if r.sections.allSatisfy({ $0.hits.isEmpty }) { log += "nothing matched\n" }
                } catch is CancellationError {
                    throw CancellationError()
                } catch { log += "this search failed: \(error.localizedDescription.prefix(200))\n" }
            }
        }
        var text = answer ?? "The AI ran out of search rounds without answering."
        // The app, not the AI, decides which citations are real.
        let re = try NSRegularExpression(pattern: #"H\d+"#)
        let inText = re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        var cited: [String] = [], invented: [String] = []
        for id in cite + inText {
            if hits[id] != nil { if !cited.contains(id) { cited.append(id) } } else if !invented.contains(id) { invented.append(id) }
        }
        for id in invented {
            text = text.replacingOccurrences(of: "\\s?\\[\(NSRegularExpression.escapedPattern(for: id))\\]", with: "", options: .regularExpression)
        }
        if !invented.isEmpty { warnings.append("It cited results that no search returned (\(invented.joined(separator: ", "))); those citations were removed.") }
        if cited.isEmpty { warnings.append("The answer cites no search result, so treat it as general knowledge, not a fact about this model.") }
        else if cited.allSatisfy({ hits[$0]?.weak == true }) { warnings.append("Every result it cites is weak: no better than chance.") }
        return SearchAnswer(question: question, answer: text, by: by, searches: searches, cited: cited.compactMap { hits[$0] }, warnings: warnings)
    }

    public static func ask(ai: AIClient, model: SourceModel, question: String, customPython: String? = nil,
                           onStep: @Sendable (String) -> Void = { _ in }, onProgress: (@Sendable (Double, String) -> Void)? = nil) async throws -> SearchAnswer {
        try await Tracer.span("Search weights: " + String(question.prefix(60)), kind: .run, input: question, output: { $0.answer }) {
            try await ask(question: question, by: ai.name,
                          modelNote: "Model: \(model.name), \(model.format.title), blocks 0 to \(max(0, model.layerCount - 1)). Example tensor names: " + model.tensors.prefix(8).map(\.name).joined(separator: ", "),
                          complete: { try await ai.complete(system: $0, prompt: $1) },
                          run: { try await search(model: model.url, query: $0, kind: $1, limit: 8, customPython: customPython, onProgress: onProgress) },
                          onStep: onStep)
        }
    }
}
