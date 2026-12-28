import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Hugging Face Hub (search, download, dataset import)

public struct HubModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let downloads: Int
    public let likes: Int
    public let gated: Bool
    public let tags: [String]
    public var author: String { id.split(separator: "/").first.map(String.init) ?? "" }
    public var name: String { id.split(separator: "/").last.map(String.init) ?? id }
}

public struct HubFile: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public init(path: String, size: Int64) { self.path = path; self.size = size }
}

public enum HuggingFaceHub {
    private static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 40)
        if let t = KeychainStore.get("huggingface"), !t.isEmpty { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private static func json(_ base: String, _ query: [String: String] = [:]) async throws -> Any {
        var c = URLComponents(string: base)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        let (d, resp) = try await URLSession.shared.data(for: request(c.url!))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let m = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["error"] as? String
            throw QAIError("Hugging Face answered HTTP \(code). \(m ?? "")")
        }
        return try JSONSerialization.jsonObject(with: d)
    }

    /// format: "gguf", "mlx" or "safetensors".
    public static func search(_ text: String, format: String, limit: Int = 40) async throws -> [HubModel] {
        var q = ["limit": "\(limit)", "sort": "downloads", "direction": "-1", "filter": format]
        let t = text.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { q["search"] = t }
        let list = try await json("https://huggingface.co/api/models", q) as? [[String: Any]] ?? []
        return list.compactMap { o in
            guard let id = o["id"] as? String else { return nil }
            let gated = (o["gated"] as? Bool) ?? ((o["gated"] as? String) != nil)
            return HubModel(id: id, downloads: (o["downloads"] as? Int) ?? 0, likes: (o["likes"] as? Int) ?? 0, gated: gated, tags: (o["tags"] as? [String]) ?? [])
        }
    }

    public static func files(_ repo: String) async throws -> [HubFile] {
        let list = try await json("https://huggingface.co/api/models/\(repo)/tree/main", ["recursive": "true"]) as? [[String: Any]] ?? []
        return list.compactMap { o in
            guard (o["type"] as? String) == "file", let p = o["path"] as? String else { return nil }
            let size = ((o["lfs"] as? [String: Any])?["size"] as? NSNumber) ?? (o["size"] as? NSNumber) ?? 0
            return HubFile(path: p, size: size.int64Value)
        }
    }

    /// The files an MLX / Safetensors model needs (skips duplicates such as .bin or original/ checkpoints).
    public static func weightFiles(_ all: [HubFile]) -> [HubFile] {
        all.filter { f in
            let n = f.path.lowercased()
            guard !f.path.contains("/") else { return false }
            return n.hasSuffix(".safetensors") || n.hasSuffix(".json") || n.hasSuffix(".jinja") || n.hasSuffix(".model") || n.hasSuffix(".txt") && n != "requirements.txt" || n == "merges.txt"
        }
    }

    /// Downloads files into `dir`, skipping any already complete. Reports bytes done and total.
    public static func download(repo: String, files: [HubFile], to dir: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        guard Disk.freeBytes(at: dir) > total + 1_000_000_000 else { throw QAIError("This download needs \(Fmt.bytes(total)) and only \(Fmt.bytes(Disk.freeBytes(at: dir))) is free.") }
        var done: Int64 = 0
        for f in files {
            try Task.checkCancellation()
            // Repository paths are untrusted: keep every file inside the destination folder.
            let comps = f.path.split(separator: "/").map(String.init)
            guard !comps.contains(".."), !f.path.hasPrefix("/") else { continue }
            let dst = dir.appendingPathComponent(f.path)
            if Disk.size(of: dst) == f.size, f.size > 0 { done += f.size; onProgress(done, total); continue }
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = f.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? f.path
            guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(enc)") else { continue }
            let base = done
            let tmp = try await Downloader().fetch(request(url)) { got in onProgress(base + got, total) }
            if f.size > 0, Disk.size(of: tmp) != f.size { try? fm.removeItem(at: tmp); throw QAIError("\(f.path) arrived incomplete. Try again — finished files are kept.") }
            try? fm.removeItem(at: dst)
            try fm.moveItem(at: tmp, to: dst)
            done += f.size
            onProgress(done, total)
        }
    }

    private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private var cont: CheckedContinuation<URL, Error>?
        private var progress: (@Sendable (Int64) -> Void)?
        private var task: URLSessionDownloadTask?
        private let lock = NSLock()

        func fetch(_ req: URLRequest, _ p: @escaping @Sendable (Int64) -> Void) async throws -> URL {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 120; cfg.timeoutIntervalForResource = 86_400
            let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { c in
                    lock.withLock { cont = c; progress = p; task = session.downloadTask(with: req) }
                    task?.resume()
                }
            } onCancel: { lock.withLock { task }?.cancel() }
        }

        private func finish(_ r: Result<URL, Error>) { let c = lock.withLock { () -> CheckedContinuation<URL, Error>? in defer { cont = nil }; return cont }; c?.resume(with: r) }

        func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
            let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                finish(.failure(QAIError(code == 401 || code == 403 ? "This model is gated. Accept its terms on huggingface.co and add your access token in Settings → General." : "Download failed (HTTP \(code))."))); return
            }
            let keep = FileManager.default.temporaryDirectory.appendingPathComponent("qai-dl-\(UUID().uuidString)")
            do { try FileManager.default.moveItem(at: loc, to: keep); finish(.success(keep)) } catch { finish(.failure(error)) }
        }
        func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite _: Int64) { progress?(n) }
        func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError e: Error?) {
            if let e { finish(.failure((e as NSError).code == NSURLErrorCancelled ? CancellationError() : e)) }
        }
    }

    /// Reads rows of a public dataset through the datasets server and converts them to traces.
    /// Raw rows of a public dataset (first split, preferring "train" or "test").
    public static func datasetRows(_ id: String, limit: Int) async throws -> [[String: Any]] {
        let base = "https://datasets-server.huggingface.co"
        guard let splits = (try await json("\(base)/splits", ["dataset": id]) as? [String: Any])?["splits"] as? [[String: Any]],
              let s = splits.first(where: { ($0["split"] as? String) == "train" }) ?? splits.first(where: { ($0["split"] as? String) == "test" }) ?? splits.first,
              let config = s["config"] as? String, let split = s["split"] as? String else { throw QAIError("That dataset has no readable split.") }
        var out: [[String: Any]] = [], offset = 0
        while out.count < limit {
            let page = try await json("\(base)/rows", ["dataset": id, "config": config, "split": split, "offset": "\(offset)", "length": "100"]) as? [String: Any]
            let rows = (page?["rows"] as? [[String: Any]])?.compactMap { $0["row"] as? [String: Any] } ?? []
            if rows.isEmpty { break }
            out += rows.prefix(limit - out.count)
            offset += rows.count
        }
        return out
    }

    public static func datasetTraces(_ id: String, limit: Int) async throws -> [Trace] {
        let base = "https://datasets-server.huggingface.co"
        guard let splits = (try await json("\(base)/splits", ["dataset": id]) as? [String: Any])?["splits"] as? [[String: Any]],
              let s = splits.first(where: { ($0["split"] as? String) == "train" }) ?? splits.first,
              let config = s["config"] as? String, let split = s["split"] as? String else { throw QAIError("That dataset has no readable split.") }
        var out: [Trace] = []
        var offset = 0
        while out.count < limit {
            let page = try await json("\(base)/rows", ["dataset": id, "config": config, "split": split, "offset": "\(offset)", "length": "100"]) as? [String: Any]
            let rows = (page?["rows"] as? [[String: Any]])?.compactMap { $0["row"] as? [String: Any] } ?? []
            if rows.isEmpty { break }
            for r in rows where out.count < limit { if let (p, a) = Trace.pair(from: r) { out.append(Trace(skill: "imported", prompt: p, answer: a, source: "hf:\(id)")) } }
            offset += rows.count
            if offset >= 5000 && out.isEmpty { break }
        }
        guard !out.isEmpty else { throw QAIError("No prompt-and-answer columns were recognised in \(id).") }
        return out
    }
}

extension Trace {
    /// Recognises the common instruction-tuning row shapes.
    public static func pair(from o: [String: Any]) -> (String, String)? {
        func s(_ keys: String...) -> String? { for k in keys { if let v = o[k] as? String, !v.isEmpty { return v } }; return nil }
        if let msgs = (o["messages"] ?? o["conversations"] ?? o["conversation"]) as? [[String: Any]] {
            func text(_ m: [String: Any]) -> String? { (m["content"] ?? m["value"]) as? String }
            func role(_ m: [String: Any]) -> String { ((m["role"] ?? m["from"]) as? String ?? "").lowercased() }
            guard let ui = msgs.firstIndex(where: { ["user", "human"].contains(role($0)) }), let p = text(msgs[ui]),
                  let a = msgs[(ui + 1)...].first(where: { ["assistant", "gpt", "model"].contains(role($0)) }).flatMap(text), !p.isEmpty, !a.isEmpty else { return nil }
            return (p, a)
        }
        guard var p = s("instruction", "prompt", "question", "problem", "query", "input"), let a = s("output", "completion", "answer", "response", "solution", "canonical_solution", "chosen") else { return nil }
        if o["instruction"] != nil, let extra = o["input"] as? String, !extra.isEmpty, extra != p { p += "\n\n" + extra }
        return (p, a)
    }
}

// MARK: - Knowledge (local retrieval over the user's own files)

/// BM25 search over plain-text files in the Brain's knowledge folder. No embeddings, no network.
public final class Knowledge: @unchecked Sendable {
    public struct Hit: Sendable, Identifiable { public let id = UUID(); public let source: String; public let text: String; public let score: Double }
    private struct Passage { let source: String; let text: String; let counts: [String: Int]; let length: Int }
    public let root: URL
    private let lock = NSLock()
    private var passages: [Passage] = []
    private var df: [String: Int] = [:]
    private var stamp = ""

    public init(root: URL) { self.root = root; try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    static let textTypes: Set<String> = ["txt", "md", "markdown", "swift", "py", "js", "ts", "tsx", "jsx", "json", "jsonl", "html", "css", "c", "h", "cpp", "rs", "go", "java", "rb", "sh", "yaml", "yml", "toml", "csv", "tex", "sql", "zig"]

    public func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func tokens(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init).filter { $0.count > 1 } }

    private func reindex() {
        let fs = files()
        let sig = fs.map { "\($0.lastPathComponent):\(Disk.size(of: $0))" }.joined(separator: "|")
        if sig == stamp { return }
        stamp = sig; passages = []; df = [:]
        for f in fs where Self.textTypes.contains(f.pathExtension.lowercased()) {
            guard Disk.size(of: f) < 8_000_000, let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            var chunk = ""
            func flush() {
                let t = Self.tokens(chunk)
                guard !t.isEmpty else { chunk = ""; return }
                var c: [String: Int] = [:]
                for w in t { c[w, default: 0] += 1 }
                for w in c.keys { df[w, default: 0] += 1 }
                passages.append(Passage(source: f.lastPathComponent, text: chunk, counts: c, length: t.count)); chunk = ""
            }
            for para in text.components(separatedBy: "\n") { chunk += para + "\n"; if chunk.count > 900 { flush() } }
            flush()
        }
    }

    public func search(_ query: String, limit: Int = 4) -> [Hit] {
        lock.lock(); defer { lock.unlock() }
        reindex()
        guard !passages.isEmpty else { return [] }
        let n = Double(passages.count), avg = Double(passages.reduce(0) { $0 + $1.length }) / n
        let q = Set(Self.tokens(query))
        return passages.compactMap { p -> Hit? in
            var s = 0.0
            for w in q {
                guard let tf = p.counts[w] else { continue }
                let idf = log(1 + (n - Double(df[w] ?? 0) + 0.5) / (Double(df[w] ?? 0) + 0.5))
                s += idf * Double(tf) * 2.2 / (Double(tf) + 1.2 * (0.25 + 0.75 * Double(p.length) / avg))
            }
            return s > 0 ? Hit(source: p.source, text: p.text, score: s) : nil
        }.sorted { $0.score > $1.score }.prefix(limit).map { $0 }
    }
}
