import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A Model Context Protocol server the person has added. Its tools join the agent's own.
public struct MCPServerConfig: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var command: String
    public var args: [String]
    public var enabled = true
    /// Show a native confirmation before every call. On by default: these tools reach outside the app.
    public var askFirst = true
    public init(name: String, command: String, args: [String] = []) { self.name = name; self.command = command; self.args = args }

    /// Splits a typed command line, respecting quotes and backslashes.
    public static func split(_ line: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?, esc = false, any = false
        for ch in line {
            if esc { cur.append(ch); esc = false; any = true; continue }
            if ch == "\\", quote != "'" { esc = true; continue }
            if let q = quote { if ch == q { quote = nil } else { cur.append(ch) }; continue }
            if ch == "\"" || ch == "'" { quote = ch; any = true; continue }
            if ch == " " || ch == "\t" || ch == "\n" { if any || !cur.isEmpty { out.append(cur); cur = ""; any = false }; continue }
            cur.append(ch)
        }
        if any || !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Reads the `mcpServers` block other apps use. Only local (stdio) servers can be imported.
    public static func parse(json data: Data) -> [(config: MCPServerConfig, env: [String: String])] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = (root["mcpServers"] as? [String: Any]) ?? (root["servers"] as? [String: Any]) else { return [] }
        return list.compactMap { name, v in
            guard let d = v as? [String: Any], let cmd = d["command"] as? String else { return nil }
            return (MCPServerConfig(name: name, command: cmd, args: d["args"] as? [String] ?? []), (d["env"] as? [String: String]) ?? [:])
        }.sorted { $0.config.name < $1.config.name }
    }
}

public struct MCPTool: Sendable, Identifiable {
    public let name: String
    public let summary: String
    public let schema: String
    public var id: String { name }
}

/// One running MCP server, spoken to over its standard input and output (newline-delimited JSON-RPC 2.0).
public final class MCPClient: @unchecked Sendable {
    public let config: MCPServerConfig
    private let process = Process()
    private let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
    private let lock = NSLock()
    private var buffer = Data(), errTail = Data()
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var dead: String?
    public private(set) var serverName = ""

    // Streamable HTTP transport: used when the "command" is an http(s) URL.
    private var httpURL: URL?
    private var httpHeaders: [String: String] = [:]
    private var sessionID: String?

    public init(_ c: MCPServerConfig) { config = c }
    deinit { stop() }

    public func start(env extra: [String: String] = [:], timeout: Double = 30) async throws {
        if let u = URL(string: config.command), ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
            httpURL = u
            // Environment entries become request headers (for example Authorization: Bearer …), kept in the Keychain.
            httpHeaders = extra
            let r = try await call("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "Quantize AI", "version": "1.4.0"]], timeout: timeout)
            serverName = ((r["serverInfo"] as? [String: Any])?["name"] as? String) ?? config.name
            _ = try? await http(["jsonrpc": "2.0", "method": "notifications/initialized"], timeout: timeout)
            return
        }
        guard let exe = config.command.contains("/") ? URL(fileURLWithPath: (config.command as NSString).expandingTildeInPath) : ToolLocator.find(config.command), FileManager.default.isExecutableFile(atPath: exe.path) else { throw QAIError("“\(config.command)” was not found. Give its full path, or install it.") }
        process.executableURL = exe; process.arguments = config.args
        var env = ToolLocator.environment(); extra.forEach { env[$0] = $1 }
        process.environment = env
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; self?.fail("The server closed its connection.") } else { self?.receive(d) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self, !d.isEmpty else { h.readabilityHandler = nil; return }
            self.lock.withLock { self.errTail.append(d); if self.errTail.count > 4000 { self.errTail.removeFirst(self.errTail.count - 4000) } }
        }
        process.terminationHandler = { [weak self] p in self?.fail("The server stopped (exit \(p.terminationStatus)).") }
        try process.run()
        let r = try await call("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "Quantize AI", "version": "1.2.0"]], timeout: timeout)
        serverName = ((r["serverInfo"] as? [String: Any])?["name"] as? String) ?? config.name
        try send(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    public func tools() async throws -> [MCPTool] {
        var out: [MCPTool] = [], cursor: String?, pages = 0
        repeat {
            let r = try await call("tools/list", cursor.map { ["cursor": $0] } ?? [:], timeout: 30)
            for t in r["tools"] as? [[String: Any]] ?? [] {
                guard let n = t["name"] as? String else { continue }
                let schema = (t["inputSchema"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: Self.compact($0), options: [.sortedKeys]) }.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                out.append(MCPTool(name: n, summary: String(((t["description"] as? String) ?? "").prefix(300)), schema: String(schema.prefix(900))))
            }
            cursor = r["nextCursor"] as? String; pages += 1
        } while cursor != nil && pages < 20
        return out
    }

    /// A schema's properties as `{"name": "type (required)"}` — all a model needs, in far fewer tokens.
    private static func compact(_ s: [String: Any]) -> [String: String] {
        let req = Set(s["required"] as? [String] ?? [])
        return (s["properties"] as? [String: Any] ?? [:]).reduce(into: [:]) { o, kv in
            let d = kv.value as? [String: Any] ?? [:]
            var t = (d["type"] as? String) ?? ((d["type"] as? [String])?.joined(separator: "|")) ?? "any"
            if let e = d["enum"] as? [Any] { t += " one of " + e.map { "\($0)" }.joined(separator: ", ") }
            o[kv.key] = t + (req.contains(kv.key) ? ", required" : "")
        }
    }

    public func run(_ tool: String, _ args: [String: Any]) async throws -> String {
        let r = try await call("tools/call", ["name": tool, "arguments": args], timeout: 180)
        var text = (r["content"] as? [[String: Any]] ?? []).map { c -> String in
            switch c["type"] as? String {
            case "text": return c["text"] as? String ?? ""
            case "resource": return ((c["resource"] as? [String: Any])?["text"] as? String) ?? "[resource]"
            case let other?: return "[\(other)]"
            default: return ""
            }
        }.joined(separator: "\n")
        if text.isEmpty, let s = r["structuredContent"], JSONSerialization.isValidJSONObject(s), let d = try? JSONSerialization.data(withJSONObject: s) { text = String(data: d, encoding: .utf8) ?? "" }
        if (r["isError"] as? Bool) == true { throw QAIError(text.isEmpty ? "The tool reported an error." : String(text.prefix(1500))) }
        return text.isEmpty ? "Done." : String(text.prefix(12_000))
    }

    public func stop() {
        stdout.fileHandleForReading.readabilityHandler = nil; stderr.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        if process.isRunning { process.terminate(); let p = process; DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { Platform.forceKill(p) } } }
        fail("Stopped.")
    }

    // MARK: wire

    private func send(_ o: [String: Any]) throws {
        var d = try JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]); d.append(10)
        try stdin.fileHandleForWriting.write(contentsOf: d)
    }

    /// One JSON-RPC message over HTTP. The reply is JSON or a server-sent-event stream; for SSE the last data line is the answer.
    private func http(_ body: [String: Any], timeout: Double) async throws -> [String: Any]? {
        guard let url = httpURL else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        if let sid = lock.withLock({ sessionID }) { req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        for (k, v) in httpHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let h = resp as? HTTPURLResponse
        if let sid = h?.value(forHTTPHeaderField: "Mcp-Session-Id") { lock.withLock { sessionID = sid } }
        guard let status = h?.statusCode, (200..<300).contains(status) else {
            throw QAIError("\(config.name) answered HTTP \(h?.statusCode ?? 0): " + String(decoding: data.prefix(300), as: UTF8.self))
        }
        if status == 202 || data.isEmpty { return [:] }      // notifications are accepted with no body
        var text = String(decoding: data, as: UTF8.self)
        if text.range(of: #"(?m)^\s*(event|data):"#, options: .regularExpression) != nil,
           let last = text.components(separatedBy: "\n").filter({ $0.hasPrefix("data:") }).last {
            text = String(last.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        }
        guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw QAIError("\(config.name) did not answer with JSON-RPC (\(text.prefix(120))).")
        }
        return o
    }

    private func call(_ method: String, _ params: [String: Any], timeout: Double) async throws -> [String: Any] {
        if httpURL != nil {
            let id = lock.withLock { () -> Int in defer { nextID += 1 }; return nextID }
            guard let o = try await http(["jsonrpc": "2.0", "id": id, "method": method, "params": params], timeout: timeout) else { return [:] }
            if let e = o["error"] as? [String: Any] { throw QAIError((e["message"] as? String) ?? "The server reported an error.") }
            return (o["result"] as? [String: Any]) ?? [:]
        }
        let id = lock.withLock { () -> Int in defer { nextID += 1 }; return nextID }
        let bomb = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
            if !Task.isCancelled { self?.resolve(id, .failure(QAIError("\(self?.config.name ?? "The server") did not answer within \(Int(timeout)) seconds."))) }
        }
        defer { bomb.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<[String: Any], Error>) in
                let gone = lock.withLock { () -> String? in if dead == nil { waiting[id] = k }; return dead }
                if let gone { k.resume(throwing: QAIError(gone)); return }
                do { try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) } catch { resolve(id, .failure(QAIError("Could not reach \(config.name): \(error.localizedDescription)"))) }
            }
        } onCancel: { resolve(id, .failure(CancellationError())) }
    }

    private func resolve(_ id: Int, _ r: Result<[String: Any], Error>) {
        lock.withLock { waiting.removeValue(forKey: id) }?.resume(with: r)
    }

    private func fail(_ why: String) {
        let (all, tail) = lock.withLock { () -> ([CheckedContinuation<[String: Any], Error>], String) in
            if dead == nil { dead = why }
            defer { waiting = [:] }
            return (Array(waiting.values), String(decoding: errTail.suffix(500), as: UTF8.self))
        }
        all.forEach { $0.resume(throwing: QAIError(why + (tail.isEmpty ? "" : "\n" + tail))) }
    }

    private func receive(_ d: Data) {
        var lines: [Data] = []
        lock.withLock {
            buffer.append(d)
            while let i = buffer.firstIndex(of: 10) { lines.append(buffer.subdata(in: buffer.startIndex..<i)); buffer.removeSubrange(buffer.startIndex...i) }
            if buffer.count > 32_000_000 { buffer.removeAll() }
        }
        for l in lines {
            guard let o = try? JSONSerialization.jsonObject(with: l) as? [String: Any] else { continue }      // servers sometimes print plain text
            if let m = o["method"] as? String {
                // A request from the server: answer ping, decline the rest. Notifications need no reply.
                if let id = o["id"] { try? send(m == "ping" ? ["jsonrpc": "2.0", "id": id, "result": [String: Any]()] : ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Not supported"]]) }
                continue
            }
            guard let id = (o["id"] as? NSNumber)?.intValue else { continue }
            if let e = o["error"] as? [String: Any] { resolve(id, .failure(QAIError((e["message"] as? String) ?? "The server reported an error."))) }
            else { resolve(id, .success((o["result"] as? [String: Any]) ?? [:])) }
        }
    }
}
