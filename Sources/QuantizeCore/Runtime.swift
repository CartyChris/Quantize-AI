import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif os(Linux)
import Glibc
#endif

// MARK: - Local model server (llama-server for GGUF, mlx_lm.server for MLX)

public final class ModelServer: @unchecked Sendable {
    public struct Options: Sendable {
        public var contextSize: Int = 4096
        public var gpuLayers: Int = 999
        public var threads: Int? = nil
        /// LoRA adapter folder (MLX) applied on top of the base model.
        public var adapterPath: String? = nil
        /// KV-cache precision for GGUF: "f16" (default), "q8_0" or "q4_0". Lower precision fits more context in the same memory.
        public var kvCacheType: String = "f16"
        /// Keep generating past a full context by sliding the window (GGUF).
        public var contextShift = false
        /// YaRN context extension factor (GGUF). 1 = off; 2 = run at twice the trained context, and so on.
        public var ropeScale: Double = 1
        /// Small model that drafts tokens for the main one (speculative decoding).
        public var draftPath: String? = nil
        /// Keep mixture-of-experts weights of the first N blocks on the CPU side (GGUF).
        public var cpuMoeLayers = 0
        /// Leave the GPU out entirely (GGUF). Slower, but works for a model or a Mac the Metal engine can't handle.
        public var cpuOnly = false
        public init(contextSize: Int = 4096, gpuLayers: Int = 999, threads: Int? = nil) {
            self.contextSize = contextSize; self.gpuLayers = gpuLayers; self.threads = threads
        }
    }

    public let modelURL: URL
    public let format: ModelFormat
    public let options: Options
    public private(set) var port: Int = 0
    public private(set) var loadSeconds: Double = 0

    private var process: Process?
    /// Set when this model is being served by Ollama instead of a process of ours.
    private var ollama: OllamaModel?
    private let lock = NSLock()
    private var tail: [String] = []

    public init(modelURL: URL, format: ModelFormat, options: Options = Options()) {
        self.modelURL = modelURL
        self.format = format == .hf ? .mlx : format
        self.options = options
    }

    public var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
    public var apiBase: String { lock.withLock { ollama } != nil ? OllamaModel.apiBase : "http://127.0.0.1:\(port)/v1" }
    /// The value to send in the OpenAI `model` field.
    public var modelField: String { if let o = lock.withLock({ ollama }) { return o.id }; return format == .gguf ? modelURL.deletingPathExtension().lastPathComponent : "default_model" }
    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return ollama != nil || (process?.isRunning ?? false) }

    private static func freePort() -> Int {
        #if os(Windows)
        return 18080 + Int.random(in: 0..<2000)
        #else
        #if os(Linux)
        let SOCK_STREAM_VALUE = Int32(SOCK_STREAM.rawValue)
        #else
        let SOCK_STREAM_VALUE = SOCK_STREAM
        #endif
        let fd = socket(AF_INET, SOCK_STREAM_VALUE, 0)
        guard fd >= 0 else { return 18080 + Int.random(in: 0..<2000) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        return bound ? Int(UInt16(bigEndian: addr.sin_port)) : 18080 + Int.random(in: 0..<2000)
        #endif
    }

    public func start(onLog: (@Sendable (String) -> Void)? = nil) async throws {
        guard format == .gguf, let blob = OllamaModel.blob(for: modelURL) else { return try await startOwn(onLog: onLog) }
        // Ollama holds this exact file too. Use our own engine when it can load it, and Ollama when it can't.
        var own: Error?
        if !OllamaModel.isLoneSplit(modelURL) {
            do { return try await startOwn(onLog: onLog) } catch is CancellationError { throw CancellationError() } catch { own = error; stop() }
        }
        let started = Date()
        do {
            let o = try await OllamaModel.load(blob: blob, stem: modelURL.deletingPathExtension().lastPathComponent)
            lock.withLock { ollama = o }
            loadSeconds = Date().timeIntervalSince(started)
        } catch is CancellationError { throw CancellationError() } catch {
            throw QAIError([own, error].compactMap { $0?.localizedDescription }.joined(separator: "\n"))
        }
    }

    private func startOwn(onLog: (@Sendable (String) -> Void)?) async throws {
        let started = Date()
        port = Self.freePort()
        let p = Process()
        if format == .gguf {
            guard let server = Engines.llama()?.server else { throw QAIError("llama-server is not available.") }
            p.executableURL = server
            var args = ["-m", modelURL.path, "--host", "127.0.0.1", "--port", "\(port)", "-c", "\(options.contextSize)", "-ngl", "\(options.gpuLayers)"]
            if options.cpuOnly { args += ["-dev", "none"] }
            if let t = options.threads { args += ["-t", "\(t)"] }
            if options.kvCacheType != "f16" { args += ["-ctk", options.kvCacheType, "-ctv", options.kvCacheType, "-fa", "on"] }
            if options.contextShift { args.append("--context-shift") }
            if let d = options.draftPath { args += ["-md", d, "--spec-type", "draft-simple", "--spec-draft-n-max", "8"] }
            if options.cpuMoeLayers > 0 { args += ["-ncmoe", "\(options.cpuMoeLayers)"] }
            if options.ropeScale > 1.01 { args += ["--rope-scaling", "yarn", "--rope-scale", String(format: "%.2f", options.ropeScale)] }
            p.arguments = args
        } else {
            guard let rt = await Engines.detectMLX() else { throw QAIError("The MLX runtime is not installed. Open Settings → Engines to install it.") }
            p.executableURL = rt.python
            var args = ["-m", "mlx_lm", "server", "--model", modelURL.path, "--host", "127.0.0.1", "--port", "\(port)"]
            if let a = options.adapterPath { args += ["--adapter-path", a] }
            if let d = options.draftPath { args += ["--draft-model", d, "--num-draft-tokens", "4"] }
            p.arguments = args
        }
        p.environment = ToolLocator.environment()
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let d = fh.availableData
            if d.isEmpty { fh.readabilityHandler = nil; return }   // end of file: leaving it set spins a core
            guard let s = String(data: d, encoding: .utf8) else { return }
            for line in s.split(whereSeparator: \.isNewline) {
                let l = String(line)
                self?.lock.lock()
                self?.tail.append(l)
                if (self?.tail.count ?? 0) > 40 { self?.tail.removeFirst() }
                self?.lock.unlock()
                onLog?(l)
            }
        }
        do { try p.run() } catch { throw QAIError("Could not start the model server: \(error.localizedDescription)") }
        lock.withLock { process = p }
        ServerRegistry.add(p.processIdentifier)

        let probe = format == .gguf ? baseURL.appendingPathComponent("health") : baseURL.appendingPathComponent("v1/models")
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            if Task.isCancelled { stop(); throw CancellationError() }
            if !p.isRunning {
                let t = lock.withLock { tail.suffix(6).joined(separator: "\n") }
                throw QAIError("The model could not be loaded.\n" + Explain.failure(t))
            }
            var req = URLRequest(url: probe, timeoutInterval: 2)
            req.httpMethod = "GET"
            if let (_, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 {
                loadSeconds = Date().timeIntervalSince(started)
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        stop()
        throw QAIError("Timed out waiting for the model to load.")
    }

    public func stop() {
        lock.lock(); let p = process, o = ollama; process = nil; ollama = nil; lock.unlock()
        o?.unload()
        guard let p else { return }
        ServerRegistry.remove(p.processIdentifier)
        (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        if p.isRunning {
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { Platform.forceKill(p) } }
        }
    }

    deinit { stop() }
}

/// A model served by the Ollama already running on this Mac. Some files need an engine the bundled llama.cpp doesn't have.
public struct OllamaModel: Sendable {
    static let apiBase = host + "/v1"
    private static let host = "http://127.0.0.1:11434"
    private static let lock = NSLock()
    private static var qwen4 = Set<String>()

    let id: String

    /// Ollama's stored copy of this file: the blob itself, or the blob the file is a hard link to.
    static func blob(for url: URL) -> URL? {
        let fm = FileManager.default, dir = LibraryScanner.ollamaRoot.appendingPathComponent("blobs"), file = url.resolvingSymlinksInPath()
        if file.deletingLastPathComponent().path == dir.resolvingSymlinksInPath().path { return file }
        func node(_ u: URL) -> [Int]? {
            guard let a = try? fm.attributesOfItem(atPath: u.path), let n = a[.systemFileNumber] as? Int, let d = a[.systemNumber] as? Int else { return nil }
            return [n, d]
        }
        guard let mine = node(file) else { return nil }
        return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).first { node($0) == mine }
    }

    /// One part of a split model under a name that hides the other parts, which llama.cpp refuses to load.
    static func isLoneSplit(_ url: URL) -> Bool {
        guard let n = (try? GGUFFile(url: url))?.metadata["split.count"]?.int, n > 1 else { return false }
        return url.lastPathComponent.firstMatch(#"-(\d{5})-of-\d{5}\.gguf$"#) == nil
    }

    /// The Ollama name for a file. Several names can share one file: a file called "…-plain" prefers the "plain" tag.
    public static func pick(_ models: [(name: String, digest: String)], digest: String, manifests: [String], stem: String) -> String? {
        func known(_ name: String) -> Bool { manifests.contains { name == $0 || name.hasSuffix("/" + $0) } }
        let mine = models.filter { $0.digest.hasSuffix(digest) || known($0.name) }.map(\.name)
        return mine.first { stem.lowercased().hasSuffix("-" + ($0.split(separator: ":").last ?? "?").lowercased()) } ?? mine.first(where: known) ?? mine.first
    }

    static func load(blob: URL, stem: String) async throws -> OllamaModel {
        let tags: [String: Any]
        do { tags = try await call("/api/tags", timeout: 10) } catch {
            try Task.checkCancellation()
            throw QAIError("This model runs through Ollama, which isn't answering. Open Ollama, then try again.")
        }
        let models = (tags["models"] as? [[String: Any]]) ?? []
        let manifests = LibraryScanner.ollamaModels().filter { $0.blob.lastPathComponent == blob.lastPathComponent }.map(\.name)
        guard let id = pick(models.compactMap { m in (m["name"] as? String).map { ($0, m["digest"] as? String ?? "") } },
                            digest: blob.lastPathComponent.replacingOccurrences(of: "sha256-", with: ""), manifests: manifests, stem: stem) else {
            throw QAIError("Ollama doesn't list this model.")
        }
        let family = ((models.first { $0["name"] as? String == id })?["details"] as? [String: Any])?["family"] as? String ?? ""
        if family.hasPrefix("qwen4") { _ = lock.withLock { qwen4.insert(id) } }
        // A request without a prompt only loads the model, so "ready" means ready.
        do { _ = try await call("/api/generate", post: ["model": id, "stream": false], timeout: 600) } catch {
            try Task.checkCancellation()
            throw error
        }
        return OllamaModel(id: id)
    }

    /// Gives the memory back right away instead of after Ollama's idle time.
    func unload() {
        let id = id
        Task.detached { _ = try? await Self.call("/api/generate", post: ["model": id, "stream": false, "keep_alive": 0], timeout: 60) }
    }

    /// Qwen4's template has its own thinking levels. Left alone it thinks at the highest one, which takes minutes on a laptop.
    static func effort(apiBase base: String, model: String, thinking: Bool?) -> String? {
        guard base == apiBase, lock.withLock({ qwen4.contains(model) }) else { return nil }
        return thinking == false ? "off" : "low"
    }

    private static func call(_ path: String, post body: [String: Any]? = nil, timeout: TimeInterval) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: host + path)!, timeoutInterval: timeout)
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, obj["error"] == nil else { throw QAIError("Ollama could not load the model. \(obj["error"] as? String ?? "HTTP \(status)")") }
        return obj
    }
}

/// Remembers which model servers this app started, so a crash or force-quit cannot leave one holding memory.
public enum ServerRegistry {
    private static let lock = NSLock()
    private static var file: URL { Engines.appSupport.appendingPathComponent("servers-\(ProcessInfo.processInfo.processIdentifier).pids") }
    private static var pids = Set<Int32>()
    static func add(_ p: Int32) { lock.withLock { pids.insert(p); write() } }
    static func remove(_ p: Int32) { lock.withLock { pids.remove(p); write() } }
    private static func write() {
        if pids.isEmpty { try? FileManager.default.removeItem(at: file) }
        else { try? pids.map(String.init).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8) }
    }
    public static func killAll() { lock.withLock { pids.forEach { Platform.terminate(pid: $0) }; pids = []; write() } }

    /// Stops servers left behind by earlier copies of the app that are no longer running.
    public static func reapOrphans() {
        #if !os(Windows)
        let dir = Engines.appSupport
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("servers-") {
            guard let owner = f.lastPathComponent.firstMatch(#"servers-(\d+)\.pids"#).flatMap(Int32.init), kill(owner, 0) != 0 else { continue }
            for pid in ((try? String(contentsOf: f, encoding: .utf8)) ?? "").split(separator: "\n").compactMap({ Int32($0) }) {
                #if os(Linux)
                let path = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")) ?? ""
                let stat = (try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8)) ?? ""
                guard let ppid = stat.components(separatedBy: ") ").last?.split(separator: " ").dropFirst().first, ppid == "1" else { continue }
                #else
                var buf = [CChar](repeating: 0, count: 4096)
                // PIDs are reused: only touch a process that really is one of our servers, now without a parent.
                guard proc_pidpath(pid, &buf, 4096) > 0 else { continue }
                let path = String(cString: buf)
                var info = proc_bsdinfo()
                let size = Int32(MemoryLayout<proc_bsdinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_ppid == 1 else { continue }
                #endif
                if path.hasSuffix("/llama-server") || path.contains("python") { Platform.terminate(pid: pid) }
            }
            try? FileManager.default.removeItem(at: f)
        }
        #endif
    }
}

// MARK: - Chat client (OpenAI-compatible, streaming)

public struct ChatMessage: Codable, Hashable, Sendable {
    public var role: String
    public var content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}

public struct ChatParams: Sendable {
    public var temperature: Double = 0.7
    public var topP: Double = 0.95
    /// 0 means no limit: generate until the model stops or the context is full.
    public var maxTokens: Int = 2048
    public var seed: Int? = nil
    public var topK: Int? = nil
    public var minP: Double? = nil
    public var repeatPenalty: Double? = nil
    /// nil = the model's own default; false asks the chat template to skip thinking.
    public var thinking: Bool? = nil
    public init(temperature: Double = 0.7, topP: Double = 0.95, maxTokens: Int = 2048, seed: Int? = nil) {
        self.temperature = temperature; self.topP = topP; self.maxTokens = maxTokens; self.seed = seed
    }
}

public enum ChatDelta: Sendable {
    case content(String)
    case reasoning(String)
    case stats(tokens: Int, tokensPerSecond: Double)
    /// Why generation stopped: "stop", "length", …
    case finish(String)
}

public enum ChatClient {
    public static func stream(server: ModelServer, messages: [ChatMessage], params: ChatParams) -> AsyncThrowingStream<ChatDelta, Error> {
        stream(apiBase: server.apiBase, model: server.modelField, messages: messages, params: params, unlimited: server.format == .gguf ? -1 : 1_000_000)
    }

    public static func stream(apiBase: String, model: String, messages: [ChatMessage], params: ChatParams, unlimited: Int = -1) -> AsyncThrowingStream<ChatDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(string: apiBase + "/chat/completions") else { throw QAIError("Bad server URL.") }
                    var req = URLRequest(url: url, timeoutInterval: 3600)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    var body: [String: Any] = [
                        "model": model, "stream": true,
                        "messages": messages.map { ["role": $0.role, "content": $0.content] },
                        "temperature": params.temperature, "top_p": params.topP, "max_tokens": params.maxTokens > 0 ? params.maxTokens : unlimited,
                        "stream_options": ["include_usage": true],
                    ]
                    if let seed = params.seed { body["seed"] = seed }
                    if let v = params.topK { body["top_k"] = v }
                    if let v = params.minP { body["min_p"] = v }
                    if let v = params.repeatPenalty { body["repeat_penalty"] = v; body["repetition_penalty"] = v }
                    if let t = params.thinking { body["chat_template_kwargs"] = ["enable_thinking": t] }
                    if let e = OllamaModel.effort(apiBase: apiBase, model: model, thinking: params.thinking) { body["reasoning_effort"] = e }
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if !(200..<300).contains(status) {
                        var text = ""
                        for try await line in bytes.lines { text += line; if text.count > 600 { break } }
                        throw QAIError("The model server returned HTTP \(status). \(text)")
                    }
                    var pieces = 0
                    var firstToken: Date?
                    var reported = false
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let d = payload.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                        if let err = obj["error"] as? [String: Any] { throw QAIError((err["message"] as? String) ?? "Generation failed.") }
                        if let c = (obj["choices"] as? [[String: Any]])?.first, let f = c["finish_reason"] as? String { continuation.yield(.finish(f)) }
                        if let choices = obj["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any] {
                            if let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty {
                                if firstToken == nil { firstToken = Date() }
                                pieces += 1
                                continuation.yield(.reasoning(r))
                            }
                            if let c = delta["content"] as? String, !c.isEmpty {
                                if firstToken == nil { firstToken = Date() }
                                pieces += 1
                                continuation.yield(.content(c))
                            }
                        }
                        if let t = obj["timings"] as? [String: Any], let n = (t["predicted_n"] as? NSNumber)?.intValue, let tps = (t["predicted_per_second"] as? NSNumber)?.doubleValue, tps > 0 {
                            reported = true
                            continuation.yield(.stats(tokens: n, tokensPerSecond: tps))
                        }
                    }
                    if !reported, let first = firstToken, pieces > 1 {
                        let dt = max(0.001, Date().timeIntervalSince(first))
                        continuation.yield(.stats(tokens: pieces, tokensPerSecond: Double(pieces - 1) / dt))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Non-interactive helper: collects a full reply.
    public static func complete(server: ModelServer, messages: [ChatMessage], params: ChatParams) async throws -> (text: String, tokensPerSecond: Double?) {
        try await Tracer.span("Local · " + server.modelURL.lastPathComponent, kind: .llm, input: messages.map(\.content).joined(separator: "\n\n"), output: { $0.text }) {
            try await completeUntraced(server: server, messages: messages, params: params)
        }
    }

    private static func completeUntraced(server: ModelServer, messages: [ChatMessage], params: ChatParams) async throws -> (text: String, tokensPerSecond: Double?) {
        var text = "", reasoning = "", tps: Double?
        for try await d in stream(server: server, messages: messages, params: params) {
            switch d {
            case .content(let c): text += c
            case .reasoning(let r): reasoning += r
            case .stats(_, let s): tps = s
            case .finish: break
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty ? reasoning.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed, tps)
    }
}

// MARK: - Library discovery

public struct LibraryModel: Identifiable, Hashable, Sendable {
    public enum Origin: String, Sendable, CaseIterable {
        case quantizeAI = "Quantize AI", lmStudio = "LM Studio", ollama = "Ollama", huggingFace = "Hugging Face", added = "Added"
    }
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let format: ModelFormat
    public let sizeBytes: Int64
    public let quant: String
    public let origin: Origin
    public let group: String
    public let modified: Date
}

public enum LibraryScanner {
    static func quantLabel(_ name: String) -> String {
        if let q = name.firstMatch(#"(?i)[-._]((?:I?Q\d+_[A-Z0-9_]+)|(?:Q\d+_\d)|F16|BF16|F32|FP16)(?:\.gguf)?$"#) { return q.uppercased() }
        if let b = name.firstMatch(#"(?i)[-._]((?:\d+)-?bit|mixed_\d_\d)$"#) { return b.lowercased().replacingOccurrences(of: "-bit", with: "bit") }
        return ""
    }

    public static func model(at url: URL, origin: LibraryModel.Origin, group: String, name: String? = nil) -> LibraryModel? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        let mod = ((try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
        if !isDir.boolValue {
            guard url.pathExtension.lowercased() == "gguf" || GGUFFile.isGGUF(url) else { return nil }
            let lower = url.lastPathComponent.lowercased()
            if lower.contains("mmproj") || lower.contains("imatrix") || lower.hasSuffix(".partial") { return nil }
            let stem = name ?? url.deletingPathExtension().lastPathComponent
            return LibraryModel(url: url, name: stem, format: .gguf, sizeBytes: Disk.size(of: url), quant: quantLabel(url.deletingPathExtension().lastPathComponent), origin: origin, group: group, modified: mod)
        }
        let cfg = url.appendingPathComponent("config.json")
        guard fm.fileExists(atPath: cfg.path) else { return nil }
        let items = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        guard items.contains(where: { $0.pathExtension == "safetensors" }) else { return nil }
        var format: ModelFormat = .hf
        var quant = ""
        if let d = try? Data(contentsOf: cfg), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            if let q = (obj["quantization"] as? [String: Any]) {
                format = .mlx
                if let b = (q["bits"] as? NSNumber)?.intValue { quant = "\(b)bit" }
            }
        }
        if format == .hf, let w = items.first(where: { $0.pathExtension == "safetensors" }), (try? ModelInspector.readSafetensorsHeader(w))?.format == "mlx" {
            format = .mlx
        }
        let label = quantLabel(url.lastPathComponent)
        return LibraryModel(url: url, name: name ?? url.lastPathComponent, format: format, sizeBytes: Disk.size(of: url), quant: label.isEmpty ? quant : label, origin: origin, group: group, modified: mod)
    }

    static func walk(_ root: URL, origin: LibraryModel.Origin, depth: Int, groupDepth: Int = 0, into out: inout [LibraryModel], group: String? = nil) {
        guard depth >= 0 else { return }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
        for item in items {
            let g = group ?? root.lastPathComponent
            if let m = model(at: item, origin: origin, group: g) { out.append(m); continue }
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                walk(item, origin: origin, depth: depth - 1, into: &out, group: groupDepth > 0 ? nil : item.lastPathComponent)
            }
        }
    }

    static var ollamaRoot: URL { ToolLocator.home.appendingPathComponent(".ollama/models") }

    /// Every model Ollama knows, and the file each one's manifest points at.
    static func ollamaModels() -> [(name: String, blob: URL, modified: Date)] {
        var out: [(name: String, blob: URL, modified: Date)] = []
        guard let e = FileManager.default.enumerator(at: ollamaRoot.appendingPathComponent("manifests"), includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let f as URL in e {
            guard (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let d = try? Data(contentsOf: f), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let layers = obj["layers"] as? [[String: Any]] else { continue }
            let comps = f.pathComponents.suffix(2)
            var display = comps.joined(separator: ":")
            if let hash = comps.last, hash.count > 30 { display = "\(comps.first ?? "model"):\(hash.prefix(8))" }
            let mod = ((try? FileManager.default.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date) ?? .distantPast
            for layer in layers where (layer["mediaType"] as? String) == "application/vnd.ollama.image.model" {
                guard let digest = layer["digest"] as? String else { continue }
                out.append((display, ollamaRoot.appendingPathComponent("blobs/" + digest.replacingOccurrences(of: ":", with: "-")), mod))
            }
        }
        return out
    }

    public static func scan(outputRoot: URL, extra: [URL]) -> [LibraryModel] {
        var out: [LibraryModel] = []
        let home = ToolLocator.home
        walk(outputRoot, origin: .quantizeAI, depth: 2, into: &out)
        out.removeAll { $0.url.path.contains("/Brain/") || $0.url.lastPathComponent.hasSuffix(".partial") }
        walk(home.appendingPathComponent(".lmstudio/models"), origin: .lmStudio, depth: 3, into: &out)
        walk(home.appendingPathComponent(".cache/lm-studio/models"), origin: .lmStudio, depth: 3, into: &out)

        // Hugging Face cache: models--org--name/snapshots/<rev>/
        let hub = home.appendingPathComponent(".cache/huggingface/hub")
        if let repos = try? FileManager.default.contentsOfDirectory(at: hub, includingPropertiesForKeys: nil) {
            for repo in repos where repo.lastPathComponent.hasPrefix("models--") {
                let name = repo.lastPathComponent.dropFirst(8).replacingOccurrences(of: "--", with: "/")
                let snaps = repo.appendingPathComponent("snapshots")
                guard let revs = try? FileManager.default.contentsOfDirectory(at: snaps, includingPropertiesForKeys: nil), let rev = revs.last else { continue }
                if let m = model(at: rev, origin: .huggingFace, group: name, name: String(name.split(separator: "/").last ?? Substring(name))) {
                    out.append(m)
                } else if let files = try? FileManager.default.contentsOfDirectory(at: rev, includingPropertiesForKeys: nil) {
                    for f in files { if let m = model(at: f, origin: .huggingFace, group: name) { out.append(m) } }
                }
            }
        }

        for o in ollamaModels() where GGUFFile.isGGUF(o.blob) {
            out.append(LibraryModel(url: o.blob, name: o.name, format: .gguf, sizeBytes: Disk.size(of: o.blob), quant: "", origin: .ollama, group: "Ollama", modified: o.modified))
        }

        for u in extra { if let m = model(at: u, origin: .added, group: "Added") { out.append(m) } }

        var seen = Set<String>()
        return out.filter { seen.insert($0.url.resolvingSymlinksInPath().path).inserted }
    }
}

// MARK: - Export to other harnesses

public enum Exporter {
    /// Registers a GGUF with Ollama via a generated Modelfile.
    public static func addToOllama(model: URL, name: String) async throws -> String {
        guard let ollama = ToolLocator.find("ollama") else { throw QAIError("Ollama is not installed.") }
        let tag = Fmt.safeName(name).lowercased()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qai-ollama-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let modelfile = dir.appendingPathComponent("Modelfile")
        try "FROM \(model.path)\n".write(to: modelfile, atomically: true, encoding: .utf8)
        let r = try await ProcessRunner.run(ollama, args: ["create", tag, "-f", modelfile.path])
        guard r.exitCode == 0 else { throw QAIError("Ollama could not import the model. \(String(r.combined.suffix(300)))") }
        return tag
    }

    /// Makes a model visible in LM Studio by linking it into its models folder.
    public static func linkIntoLMStudio(model: URL, name: String) throws -> URL {
        let root = ToolLocator.home.appendingPathComponent(".lmstudio/models/quantize-ai", isDirectory: true)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        fm.fileExists(atPath: model.path, isDirectory: &isDir)
        if isDir.boolValue {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let dst = root.appendingPathComponent(model.lastPathComponent)
            try? fm.removeItem(at: dst)
            try fm.createSymbolicLink(at: dst, withDestinationURL: model)
            return dst
        }
        let folder = root.appendingPathComponent(Fmt.safeName(name), isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let dst = folder.appendingPathComponent(model.lastPathComponent)
        try? fm.removeItem(at: dst)
        try fm.createSymbolicLink(at: dst, withDestinationURL: model)
        return dst
    }
}
