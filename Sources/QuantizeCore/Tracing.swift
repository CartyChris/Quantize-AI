import Foundation

// MARK: - Tracing
//
// Every AI call, local-model call and tool call becomes a span. Parentage comes from a task-local value, so nested and
// concurrent work (a Code Gym round asking the teacher three things at once) builds the right tree with no plumbing.
// Spans are kept in memory (the last 4,000) and can be exported as JSON. Cheap local heuristics flag runs that have gone
// wrong (circular, empty, lost context, error cascades) without another model call.

public struct Span: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case run, llm, tool }
    public let id: Int
    public let parent: Int?
    public let name: String
    public let kind: Kind
    public let start: Date
    public var ms: Int?
    /// Characters sent in (the prompt) and received back: the in/out sizes that reveal context loss and empty answers.
    public var inChars = 0
    public var outChars = 0
    public var input = ""
    public var output = ""
    public var error: String?
}

public struct TraceFlag: Hashable, Sendable {
    public enum Severity: String, Sendable { case high, medium }
    public let id: String
    public let severity: Severity
    public let message: String
}

public final class Tracer: @unchecked Sendable {
    public static let shared = Tracer()
    @TaskLocal static var parent: Int?

    private let lock = NSLock()
    private var spans: [Span] = []
    private var seq = 0
    private static let keep = 4000
    private static let clip = 4000

    public func snapshot() -> [Span] { lock.withLock { spans } }
    public func clear() { lock.withLock { spans = [] } }

    /// Runs `body` inside a span. Children started inside it (on this task or tasks it creates) nest under it.
    public static func span<T>(_ name: String, kind: Span.Kind, input: String = "", output: @escaping (T) -> String = { _ in "" }, _ body: () async throws -> T) async rethrows -> T {
        let id = shared.begin(name, kind: kind, input: input)
        do {
            let value = try await $parent.withValue(id) { try await body() }
            shared.end(id, output: output(value), error: nil)
            return value
        } catch {
            shared.end(id, output: "", error: error is CancellationError ? "Cancelled" : error.localizedDescription)
            throw error
        }
    }

    private func begin(_ name: String, kind: Span.Kind, input: String) -> Int {
        lock.withLock {
            seq += 1
            spans.append(Span(id: seq, parent: Tracer.parent, name: name, kind: kind, start: Date(), inChars: input.count, input: String(input.suffix(Tracer.clip))))
            if spans.count > Tracer.keep { spans.removeFirst(spans.count - Tracer.keep) }
            return seq
        }
    }

    private func end(_ id: Int, output: String, error: String?) {
        lock.withLock {
            // Search from the end: spans finish out of order, so the newest match is found by id, never by position.
            guard let i = spans.lastIndex(where: { $0.id == id }) else { return }
            spans[i].ms = Int(Date().timeIntervalSince(spans[i].start) * 1000)
            spans[i].outChars = output.count
            spans[i].output = String(output.prefix(Tracer.clip))
            spans[i].error = error
        }
    }

    // MARK: Reading

    public struct Node: Identifiable, Sendable {
        public let span: Span
        public var children: [Node]
        public var id: Int { span.id }
        public var depth: Int { 1 + (children.map(\.depth).max() ?? 0) }
        public var all: [Span] { [span] + children.flatMap(\.all) }
    }

    /// The tree, built on read: newest runs first.
    public static func tree(_ spans: [Span]) -> [Node] {
        let ids = Set(spans.map(\.id))
        var kids: [Int: [Span]] = [:]
        for s in spans { if let p = s.parent, ids.contains(p) { kids[p, default: []].append(s) } }
        func node(_ s: Span) -> Node { Node(span: s, children: (kids[s.id] ?? []).map(node)) }
        return spans.filter { $0.parent == nil || !ids.contains($0.parent!) }.reversed().map(node)
    }

    static func shingles(_ text: String, _ k: Int = 5) -> Set<String> {
        let w = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard w.count >= k else { return [] }
        return Set((0...(w.count - k)).map { w[$0..<($0 + k)].joined(separator: " ") })
    }

    /// Heuristics for one run. Every flag says why, in plain language.
    public static func flags(_ run: Node) -> [TraceFlag] {
        var out: [TraceFlag] = []
        let llm = run.all.filter { $0.kind == .llm }.sorted { $0.id < $1.id }
        // Circular: two model steps that are mostly the same text. Guarded on raw length, not shingle count,
        // because repetitive text has few unique shingles and a count floor would exclude exactly these runs.
        let sh = llm.map { shingles($0.output) }
        outer: for i in llm.indices {
            for j in llm.indices where j > i && llm[i].output.count > 200 {
                let a = sh[i], b = sh[j]
                guard !a.isEmpty, !b.isEmpty else { continue }
                let sim = Double(a.intersection(b).count) / Double(a.union(b).count)
                if sim > 0.62 {
                    out.append(TraceFlag(id: "circular", severity: .high, message: "Steps \(i + 1) and \(j + 1) are \(Int(sim * 100))% the same text: the model is going in circles, not making progress."))
                    break outer
                }
            }
        }
        // Empty: it was asked something substantial and returned almost nothing.
        if let e = llm.first(where: { $0.error == nil && $0.ms != nil && $0.inChars > 400 && $0.output.trimmingCharacters(in: .whitespacesAndNewlines).count < 20 }) {
            out.append(TraceFlag(id: "empty", severity: .medium, message: "“\(e.name)” returned almost nothing to a \(e.inChars)-character prompt (it may have spent its budget thinking)."))
        }
        // Context drop between consecutive calls to the same model.
        for (a, b) in zip(llm, llm.dropFirst()) where a.name == b.name && a.inChars > 8000 && b.inChars < a.inChars * 35 / 100 {
            out.append(TraceFlag(id: "context-drop", severity: .high, message: "The prompt to \(a.name) shrank from \(a.inChars) to \(b.inChars) characters between two steps: earlier context was probably lost, not summarised."))
            break
        }
        let errors = run.all.filter { $0.error != nil && $0.error != "Cancelled" }.count
        if errors >= 3 { out.append(TraceFlag(id: "error-cascade", severity: .high, message: "\(errors) calls failed in this run. Continuing spends time and money without changing the outcome.")) }
        if run.depth > 8 { out.append(TraceFlag(id: "runaway-depth", severity: .medium, message: "Calls are nested \(run.depth) deep, which usually means a loop.")) }
        return out
    }

    public func export(to url: URL) throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        try enc.encode(snapshot()).write(to: url, options: .atomic)
    }
}
