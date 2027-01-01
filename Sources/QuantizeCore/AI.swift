import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

// MARK: - Provider configuration

public enum AIProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case claudeCode, codex, zai, openAICompatible, anthropicCompatible, opencode, gemini, kimi, qwen, goose, local, customCLI

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .zai: return "Z.ai Coding Plan"
        case .openAICompatible: return "OpenAI-compatible API"
        case .anthropicCompatible: return "Anthropic-compatible API"
        case .opencode: return "opencode"
        case .gemini: return "Gemini CLI"
        case .kimi: return "Kimi Code"
        case .qwen: return "Qwen Code"
        case .goose: return "Goose"
        case .local: return "Model loaded in Chat"
        case .customCLI: return "Custom CLI"
        }
    }

    public var subtitle: String {
        switch self {
        case .claudeCode: return "Uses your Claude subscription through the claude CLI"
        case .codex: return "Uses your ChatGPT subscription through the codex CLI"
        case .zai: return "GLM models through your Z.ai coding plan key"
        case .openAICompatible: return "OpenAI, OpenRouter, Ollama, LM Studio, or any /chat/completions endpoint"
        case .anthropicCompatible: return "Anthropic API or any /v1/messages endpoint"
        case .opencode: return "Uses whatever provider opencode is signed in to"
        case .gemini: return "Uses your Google account through the gemini CLI"
        case .kimi: return "Uses your Kimi plan through the kimi CLI"
        case .qwen: return "Uses your Qwen account through the qwen CLI"
        case .goose: return "Uses whatever provider goose is set up with"
        case .local: return "Let the local model you loaded in Chat drive the app — fully offline"
        case .customCLI: return "Any command that reads a prompt and prints a reply (ZCode, Aider, your own scripts…)"
        }
    }

    public var symbol: String {
        switch self {
        case .claudeCode: return "sparkle"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .zai: return "bolt.horizontal.circle"
        case .openAICompatible: return "network"
        case .anthropicCompatible: return "server.rack"
        case .opencode: return "terminal"
        case .gemini: return "diamond"
        case .kimi: return "moon.stars"
        case .qwen: return "cloud"
        case .goose: return "bird"
        case .local: return "laptopcomputer"
        case .customCLI: return "apple.terminal"
        }
    }

    public var cliName: String? {
        switch self {
        case .claudeCode: return "claude"
        case .codex: return "codex"
        case .opencode: return "opencode"
        case .gemini: return "gemini"
        case .kimi: return "kimi"
        case .qwen: return "qwen"
        case .goose: return "goose"
        default: return nil
        }
    }

    public var needsKey: Bool { self == .zai || self == .openAICompatible || self == .anthropicCompatible }
    public var usesBaseURL: Bool { needsKey }

    public var defaultBaseURL: String {
        switch self {
        case .zai: return "https://api.z.ai/api/anthropic"
        case .openAICompatible: return "https://api.openai.com/v1"
        case .anthropicCompatible: return "https://api.anthropic.com"
        default: return ""
        }
    }

    public var defaultModel: String {
        switch self {
        case .zai: return "glm-4.6"
        case .anthropicCompatible: return "claude-opus-5-5"
        case .openAICompatible: return ""
        default: return ""
        }
    }
}

public struct AIProviderConfig: Codable, Hashable, Identifiable, Sendable {
    public var kind: AIProviderKind
    public var model: String
    public var baseURL: String
    public var command: String

    public var id: String { kind.rawValue }

    public init(kind: AIProviderKind, model: String? = nil, baseURL: String? = nil, command: String = "") {
        self.kind = kind
        self.model = model ?? kind.defaultModel
        self.baseURL = baseURL ?? kind.defaultBaseURL
        self.command = command
    }

    public var displayName: String { model.isEmpty ? kind.title : "\(kind.title) · \(model)" }
}

// MARK: - Keychain

public enum KeychainStore {
    private static let service = "ai.quantize.app.providers"

    #if canImport(Security)
    public static func set(_ value: String, for account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    public static func get(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    #else
    public static func set(_ value: String, for account: String) { SecretsFile.set(value, for: account) }
    public static func get(_ account: String) -> String? { SecretsFile.read()[account] }
    #endif
}

// MARK: - Client

public struct AIClient: Sendable {
    public let config: AIProviderConfig
    public let apiKey: String?
    public var timeout: TimeInterval = 420

    public init(config: AIProviderConfig, apiKey: String? = nil) {
        self.config = config
        self.apiKey = apiKey ?? (config.kind.needsKey ? KeychainStore.get(config.id) : nil)
    }

    public var name: String { config.displayName }

    /// Whether this provider looks usable without making a request.
    public func availability() -> (ok: Bool, detail: String) {
        if let cli = config.kind.cliName {
            if let u = ToolLocator.find(cli) { return (true, u.path) }
            return (false, "The \(cli) command was not found on this Mac.")
        }
        if config.kind == .customCLI {
            return config.command.trimmingCharacters(in: .whitespaces).isEmpty ? (false, "Enter a command.") : (true, config.command)
        }
        if config.kind == .local { return config.baseURL.isEmpty ? (false, "Load a model in Chat first.") : (true, config.baseURL) }
        if config.baseURL.isEmpty { return (false, "Enter a base URL.") }
        let local = config.baseURL.contains("localhost") || config.baseURL.contains("127.0.0.1")
        if (apiKey ?? "").isEmpty && !local { return (false, "Add an API key.") }
        if config.model.isEmpty { return (false, "Choose a model.") }
        return (true, config.baseURL)
    }

    /// Cheap sign-in check for subscription CLIs. Returns nil when it cannot be determined.
    public func signedIn() async -> Bool? {
        switch config.kind {
        case .claudeCode:
            guard let exe = ToolLocator.find("claude"), let r = try? await ProcessRunner.run(exe, args: ["auth", "status"]) else { return nil }
            if let d = r.stdout.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let v = obj["loggedIn"] as? Bool { return v }
            return nil
        case .codex:
            guard let exe = ToolLocator.find("codex"), let r = try? await ProcessRunner.run(exe, args: ["login", "status"]) else { return nil }
            let text = r.combined.lowercased()
            if text.contains("not logged in") { return false }
            if text.contains("logged in") { return true }
            return r.exitCode == 0 ? nil : false
        default:
            return nil
        }
    }

    /// Every AI request in the app passes through here, so this one place traces them all.
    public func complete(system rawSystem: String, prompt: String) async throws -> String {
        try await Tracer.span(config.kind.title, kind: .llm, input: rawSystem + "\n\n" + prompt, output: { $0 }) {
            try await completeUntraced(system: rawSystem, prompt: prompt)
        }
    }

    private func completeUntraced(system rawSystem: String, prompt: String) async throws -> String {
        let system = rawSystem + AIContext.suffix
        let text: String
        switch config.kind {
        case .claudeCode: text = try await runClaude(system: system, prompt: prompt)
        case .codex: text = try await runCodex(system: system, prompt: prompt)
        case .opencode: text = try await runSimpleCLI("opencode", args: ["run"] + (config.model.isEmpty ? [] : ["--model", config.model]), system: system, prompt: prompt, promptAsArg: true)
        case .gemini: text = try await runSimpleCLI("gemini", args: (config.model.isEmpty ? [] : ["-m", config.model]) + ["-p"], system: system, prompt: prompt, promptAsArg: true)
        case .kimi: text = try await runSimpleCLI("kimi", args: (config.model.isEmpty ? [] : ["-m", config.model]) + ["-p"], system: system, prompt: prompt, promptAsArg: true)
        case .qwen: text = try await runSimpleCLI("qwen", args: (config.model.isEmpty ? [] : ["-m", config.model]) + ["-p"], system: system, prompt: prompt, promptAsArg: true)
        case .goose: text = try await runSimpleCLI("goose", args: ["run", "-q", "--no-session", "-t"], system: system, prompt: prompt, promptAsArg: true)
        case .local:
            guard !config.baseURL.isEmpty else { throw QAIError("Load a model in Chat first, then it can act as the AI.") }
            text = try await openAI(system: system, prompt: prompt)
        case .customCLI: text = try await runCustom(system: system, prompt: prompt)
        case .openAICompatible: text = try await openAI(system: system, prompt: prompt)
        case .zai, .anthropicCompatible: text = try await anthropic(system: system, prompt: prompt)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw QAIError("\(config.kind.title) returned an empty reply.") }
        return trimmed
    }

    // MARK: CLIs

    private func scratchDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("quantize-ai-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func runWithTimeout(_ exe: URL, args: [String], cwd: URL, stdin: String?, env: [String: String]? = nil) async throws -> ProcessResult {
        let handle = ProcessHandle()
        let limit = timeout
        let watchdog = Task {
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            if !Task.isCancelled { handle.cancel() }
        }
        defer { watchdog.cancel() }
        do {
            return try await ProcessRunner.run(exe, args: args, env: env ?? ToolLocator.environment(), cwd: cwd, stdin: stdin, handle: handle)
        } catch is CancellationError {
            if Task.isCancelled { throw CancellationError() }
            throw QAIError("\(config.kind.title) did not answer within \(Int(limit / 60)) minutes.")
        }
    }

    private func runClaude(system: String, prompt: String) async throws -> String {
        guard let exe = ToolLocator.find("claude") else { throw QAIError("Claude Code is not installed. Install it from claude.com/claude-code, then sign in with `claude`.") }
        // The app only wants text back. Without these, every tool server and skill the user has set up for Claude Code is sent along
        // with each request, which can be larger than the model's whole context window.
        var args = ["-p", "--output-format", "json", "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands", "--tools", "", "--system-prompt", system]
        if !config.model.isEmpty { args += ["--model", config.model] }
        let dir = scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Lift Claude Code's own output cap so long answers (whole files, many exercises) are not cut off.
        let r = try await runWithTimeout(exe, args: args, cwd: dir, stdin: prompt, env: ToolLocator.environment(extra: ["CLAUDE_CODE_MAX_OUTPUT_TOKENS": "64000"]))
        if let data = r.stdout.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if (obj["is_error"] as? Bool) == true {
                let why = (obj["result"] as? String) ?? "request failed"
                let signIn = ["log in", "login", "sign in", "api key", "authenticat"].contains { why.localizedCaseInsensitiveContains($0) }
                throw QAIError("Claude Code: \(why)" + (signIn ? " Run `claude` in Terminal to sign in." : ""))
            }
            if let s = obj["result"] as? String { return s }
        }
        guard r.exitCode == 0 else {
            throw QAIError("Claude Code failed (exit \(r.exitCode)). \(String((r.stderr.isEmpty ? r.stdout : r.stderr).suffix(400)))")
        }
        return r.stdout
    }

    private func runCodex(system: String, prompt: String) async throws -> String {
        guard let exe = ToolLocator.find("codex") else { throw QAIError("Codex is not installed. Install it with `npm i -g @openai/codex`, then sign in with `codex`.") }
        let dir = scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("reply.txt")
        var args = ["exec", "--skip-git-repo-check", "--ephemeral", "-s", "read-only", "--color", "never", "-o", out.path]
        if !config.model.isEmpty { args += ["-m", config.model] }
        args.append("-")
        let r = try await runWithTimeout(exe, args: args, cwd: dir, stdin: system + "\n\n" + prompt)
        if let s = try? String(contentsOf: out, encoding: .utf8), !s.isEmpty { return s }
        guard r.exitCode == 0 else {
            throw QAIError("Codex failed (exit \(r.exitCode)). \(String((r.stderr.isEmpty ? r.stdout : r.stderr).suffix(400)))")
        }
        return r.stdout
    }

    private func runSimpleCLI(_ name: String, args: [String], system: String, prompt: String, promptAsArg: Bool) async throws -> String {
        guard let exe = ToolLocator.find(name) else { throw QAIError("The \(name) command was not found on this Mac.") }
        let dir = scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let full = system + "\n\n" + prompt
        let r = try await runWithTimeout(exe, args: promptAsArg ? args + [full] : args, cwd: dir, stdin: promptAsArg ? nil : full)
        guard r.exitCode == 0 else {
            throw QAIError("\(name) failed (exit \(r.exitCode)). \(String((r.stderr.isEmpty ? r.stdout : r.stderr).suffix(400)))")
        }
        return r.stdout
    }

    private func runCustom(system: String, prompt: String) async throws -> String {
        let template = config.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty else { throw QAIError("Enter a command for the custom CLI provider.") }
        let dir = scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let full = system + "\n\n" + prompt
        let promptFile = dir.appendingPathComponent("prompt.txt")
        try full.write(to: promptFile, atomically: true, encoding: .utf8)
        let usesPlaceholder = template.contains("{prompt}") || template.contains("{prompt_file}")
        // Windows runs the template in PowerShell, whose variables are not parsed again (cmd's %VAR% would be).
        #if os(Windows)
        let vars = ("$env:QAI_PROMPT_FILE", "$env:QAI_PROMPT")
        let shell = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe")
        let flags = ["-NoProfile", "-NonInteractive", "-Command"]
        #else
        let vars = ("\"$QAI_PROMPT_FILE\"", "\"$QAI_PROMPT\"")
        #if os(macOS)
        let shell = URL(fileURLWithPath: "/bin/zsh")
        #else
        let shell = URL(fileURLWithPath: "/bin/sh")
        #endif
        let flags = ["-c"]
        #endif
        let command = template
            .replacingOccurrences(of: "{prompt_file}", with: vars.0)
            .replacingOccurrences(of: "{prompt}", with: vars.1)
        let handle = ProcessHandle()
        let limit = timeout
        let watchdog = Task { try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000)); if !Task.isCancelled { handle.cancel() } }
        defer { watchdog.cancel() }
        let env = ToolLocator.environment(extra: ["QAI_PROMPT": full, "QAI_PROMPT_FILE": promptFile.path])
        let r = try await ProcessRunner.run(shell, args: flags + [command], env: env, cwd: dir, stdin: usesPlaceholder ? nil : full, handle: handle)
        guard r.exitCode == 0 else {
            throw QAIError("Custom CLI failed (exit \(r.exitCode)). \(String((r.stderr.isEmpty ? r.stdout : r.stderr).suffix(400)))")
        }
        return r.stdout
    }

    // MARK: HTTP APIs

    /// How many times a reply cut off by a length limit is resumed. High enough to be effectively unlimited.
    static let maxContinuations = 64

    private func post(_ url: URL, headers: [String: String], body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status), let obj else {
            var detail = String(data: data.prefix(500), encoding: .utf8) ?? ""
            if let err = obj?["error"] as? [String: Any], let m = err["message"] as? String { detail = m }
            else if let m = obj?["error"] as? String { detail = m }
            throw QAIError("\(config.kind.title) request failed (HTTP \(status)). \(detail)")
        }
        return obj
    }

    private func openAI(system: String, prompt: String) async throws -> String {
        let base = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/chat/completions") else { throw QAIError("Invalid base URL.") }
        var headers: [String: String] = [:]
        if let k = apiKey, !k.isEmpty { headers["Authorization"] = "Bearer \(k)" }
        var messages: [[String: Any]] = [["role": "system", "content": system], ["role": "user", "content": prompt]]
        var text = ""
        // A reply cut off by the provider's length limit is continued, not returned half-finished.
        for _ in 0..<Self.maxContinuations {
            var body: [String: Any] = ["model": config.model, "stream": false, "messages": messages]
            if let e = OllamaModel.effort(apiBase: base, model: config.model, thinking: nil) { body["reasoning_effort"] = e }
            let obj = try await post(url, headers: headers, body: body)
            guard let choices = obj["choices"] as? [[String: Any]], let msg = choices.first?["message"] as? [String: Any] else {
                throw QAIError("Unexpected reply shape from \(config.kind.title).")
            }
            let content = (msg["content"] as? String) ?? ""
            let part = content.isEmpty ? ((msg["reasoning_content"] as? String) ?? "") : content
            // A continuation that only repeats earlier text means the model is looping, not finishing: stop.
            if text.count > 200, part.count > 80, text.contains(String(part.prefix(80))) { break }
            text += part
            guard (choices.first?["finish_reason"] as? String) == "length", !part.isEmpty else { break }
            messages = [["role": "system", "content": system], ["role": "user", "content": prompt], ["role": "assistant", "content": text],
                        ["role": "user", "content": "Continue exactly where you stopped. Do not repeat anything and do not add commentary."]]
        }
        return text
    }

    private func anthropic(system: String, prompt: String) async throws -> String {
        var base = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if !base.hasSuffix("/v1") { base += "/v1" }
        guard let url = URL(string: base + "/messages") else { throw QAIError("Invalid base URL.") }
        let key = apiKey ?? ""
        let headers = ["x-api-key": key, "Authorization": "Bearer \(key)", "anthropic-version": "2023-06-01"]
        var text = ""
        // Claude continues an assistant turn that is passed back to it, so a reply that hits max_tokens is resumed, not cut off.
        for _ in 0..<Self.maxContinuations {
            var messages: [[String: Any]] = [["role": "user", "content": prompt]]
            if !text.isEmpty { messages.append(["role": "assistant", "content": text]) }
            let obj = try await post(url, headers: headers, body: ["model": config.model, "max_tokens": 32_000, "system": system, "messages": messages])
            guard let content = obj["content"] as? [[String: Any]] else { throw QAIError("Unexpected reply shape from \(config.kind.title).") }
            let part = content.compactMap { $0["text"] as? String }.joined()
            if text.count > 200, part.count > 80, text.contains(String(part.prefix(80))) { break }
            text += part
            guard (obj["stop_reason"] as? String) == "max_tokens", !part.isEmpty else { break }
        }
        return text
    }

    /// Lists model ids from an OpenAI-compatible `/models` endpoint.
    public func listModels() async throws -> [String] {
        var base = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if config.kind != .openAICompatible, !base.hasSuffix("/v1") { base += "/v1" }
        guard let url = URL(string: base + "/models") else { throw QAIError("Invalid base URL.") }
        var req = URLRequest(url: url, timeoutInterval: 20)
        if let k = apiKey, !k.isEmpty {
            req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization")
            if config.kind != .openAICompatible {
                req.setValue(k, forHTTPHeaderField: "x-api-key")
                req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            }
        }
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let list = obj["data"] as? [[String: Any]] else {
            throw QAIError("This endpoint did not return a model list.")
        }
        return list.compactMap { $0["id"] as? String }.sorted()
    }
}

/// Standing context added to every AI request: the user's machine profile and Brain notes.
public enum AIContext {
    private static let lock = NSLock()
    private static var _text = ""
    public static var text: String {
        get { lock.lock(); defer { lock.unlock() }; return _text }
        set { lock.lock(); _text = newValue; lock.unlock() }
    }
    static var suffix: String { let t = text; return t.isEmpty ? "" : "\n\nSTANDING CONTEXT FROM THE USER\n" + t }
}

// MARK: - Planner / judge prompts

public struct AIPlan: Decodable, Sendable {
    public struct Override: Decodable, Sendable { public var pattern: String; public var type: String?; public var bits: Double? }
    public struct Step: Decodable, Sendable {
        public var quant: String
        public var enabled: Bool?
        public var rationale: String?
        public var tokenEmbeddingType: String?
        public var outputTensorType: String?
        public var overrides: [Override]?
        public var groupSize: Int?
    }
    public var summary: String?
    public var recommended: String?
    public var useImatrix: Bool?
    public var calibrationFocus: String?
    @Lossy public var steps: [Step]
}

public struct AIJudgement: Decodable, Sendable {
    public var score: Double?
    public var verdict: String?
    public var summary: String?
    public var retry: AIPlan.Step?
}

public struct AIFinal: Decodable, Sendable {
    public var recommended: String?
    public var headline: String?
    public var reasoning: String?
    public var tips: [String]?
}

public enum AIPrompts {
    public static let system = """
    You are Quantize AI's compression engineer: an expert in LLM quantization (llama.cpp GGUF k-quants and i-quants, importance matrices, per-tensor type overrides; Apple MLX affine quantization, mixed-bit recipes, group sizes). \
    Your job is to shrink models so they run well on consumer Macs while preserving as much of the original model's capability as possible. \
    Be concrete and conservative: protect the tensors that matter most (token embeddings, output head, first and last blocks, attention value/output and MLP down projections) before spending bits elsewhere. \
    Always answer with exactly one JSON object and nothing else — no prose before or after, no markdown fences.
    """

    static func catalogText(_ format: ModelFormat) -> String {
        QuantCatalog.options(for: format).map {
            "- \($0.key) (~\(String(format: "%.2f", $0.bpw)) bpw\($0.needsImatrix ? ", needs imatrix" : "")): \($0.blurb)"
        }.joined(separator: "\n")
    }

    public static func plan(model: SourceModel, target: ModelFormat? = nil, hardware: Hardware, budgetGB: Double, context: Int, goal: String, current: [LadderStep]) -> String {
        let format: ModelFormat = target ?? (model.format == .gguf ? .gguf : .mlx)
        let overrideHelp: String
        if format == .gguf {
            overrideHelp = """
            GGUF customisation per step (all optional):
            - "token_embedding_type" / "output_tensor_type": one of \(QuantCatalog.ggufTensorTypes.joined(separator: ", "))
            - "overrides": [{"pattern": "<plain substring of the tensor name — no wildcards, no regex>", "type": "<ggml type>"}]
              Tensor names look like: token_embd.weight, output.weight, blk.<N>.attn_q.weight, blk.<N>.attn_k.weight, blk.<N>.attn_v.weight, blk.<N>.attn_output.weight, blk.<N>.ffn_gate.weight, blk.<N>.ffn_up.weight, blk.<N>.ffn_down.weight (N = 0 … layers-1). Use "blk.0." for the first block and "blk.<layers-1>." for the last.
            - "use_imatrix" (top level): true to compute an importance matrix first (strongly recommended at 4 bits and below).
            """
        } else {
            overrideHelp = """
            MLX customisation per step (all optional):
            - "group_size": 32, 64 (default) or 128 — smaller groups cost ~0.25 bpw more but preserve quality
            - "overrides": [{"pattern": "<plain substring of the module path — no wildcards, no regex — e.g. lm_head, embed_tokens, layers.0., v_proj, down_proj>", "bits": <2-8, or 16 to leave unquantized>}]
              Use "layers.0." for the first block and "layers.<layers-1>." for the last.
            """
        }
        return """
        Plan a quantization ladder for this model.

        MODEL
        \(model.plannerCard)

        TARGET MACHINE
        chip: \(hardware.chip)
        installed_memory: \(Int(hardware.ramGB.rounded())) GB
        memory_budget_for_the_model: \(String(format: "%.0f", budgetGB)) GB (the model plus a \(context)-token context should use at most ~70% of this to run comfortably)
        kv_cache_bytes_per_token: \(model.kvBytesPerToken)

        USER GOAL
        \(goal.isEmpty ? "Best general-purpose quality that fits the budget." : goal)

        AVAILABLE STEPS (\(format.title))
        \(catalogText(format))

        \(overrideHelp)

        CURRENT DEFAULT LADDER
        \(current.map { "\($0.label)\($0.enabled ? "" : " (off)")" }.joined(separator: ", "))

        Rules:
        - Every step is quantized from the original weights (never chained), walking from largest to smallest; each is saved as its own file.
        - Only include steps smaller than the source precision. 3 to 7 enabled steps is ideal.
        - Include at least one step that fits the budget comfortably, and name it in "recommended".
        - Estimated file size = parameters × bpw / 8. Do the arithmetic.
        - Add protective overrides only where they are worth the bytes; explain each choice in one sentence.

        Reply with JSON:
        {"summary": "<2-3 sentences: the strategy and why>", "recommended": "<step key>", "use_imatrix": <bool>, "calibration_focus": "<general|code|chat|reasoning|multilingual>",
         "steps": [{"quant": "<step key>", "enabled": true, "rationale": "<one sentence>", "token_embedding_type": null, "output_tensor_type": null, "overrides": [], "group_size": null}]}
        """
    }

    public static func judge(model: SourceModel, step: LadderStep, metrics: StepMetrics, reference: StepMetrics?, history: [(String, StepMetrics)], budgetGB: Double, canRetry: Bool) -> String {
        func line(_ label: String, _ m: StepMetrics) -> String {
            var parts = ["\(label): size \(Fmt.bytes(m.sizeBytes))", String(format: "%.2f bpw", m.bpw)]
            if let p = m.perplexity { parts.append(String(format: "perplexity %.3f", p)) }
            if let k = m.kld { parts.append(String(format: "mean KL divergence %.5f", k)) }
            if let t = m.top1 { parts.append(String(format: "same-top-token %.1f%%", t)) }
            if let s = m.tokensPerSecond { parts.append(String(format: "%.0f tok/s", s)) }
            return parts.joined(separator: ", ")
        }
        var probes = ""
        for (i, a) in metrics.probes.enumerated() {
            let ref = reference?.probes.first { $0.prompt == a.prompt }?.answer ?? "(no reference answer)"
            probes += "\nPROBE \(i + 1) [\(a.category)]: \(a.prompt)\nREFERENCE ANSWER: \(String(ref.prefix(700)))\nQUANTIZED ANSWER: \(String(a.answer.prefix(700)))\n"
        }
        let fmtHelp = step.format == .gguf
            ? "For a retry on GGUF you may set token_embedding_type, output_tensor_type and overrides ([{pattern,type}] with ggml types such as q8_0, q6_k, q5_k). A pattern is a plain substring of the tensor name (no wildcards or regex): attn_v, attn_output, ffn_down, blk.0., blk.\(max(0, model.layerCount - 1))."
            : "For a retry on MLX you may set group_size (32/64) and overrides ([{pattern,bits}]). A pattern is a plain substring of the module path (no wildcards or regex): lm_head, embed_tokens, v_proj, down_proj, layers.0., layers.\(max(0, model.layerCount - 1))."
        return """
        Judge one quantization step of \(model.name) (\(Fmt.params(model.paramCount)) params, originally \(model.precisionLabel)).

        \(reference.map { line("REFERENCE", $0) } ?? "REFERENCE: not measured")
        \(history.map { line("EARLIER STEP \($0.0)", $0.1) }.joined(separator: "\n"))
        \(line("THIS STEP \(step.label)", metrics))
        Customisations used: \(step.hasCustomizations ? "embeddings=\(step.tokenEmbeddingType ?? "-"), output=\(step.outputTensorType ?? "-"), overrides=\(step.overrides.map { "\($0.pattern)→\($0.type)" }.joined(separator: " "))" : "none")
        Memory budget: \(String(format: "%.0f", budgetGB)) GB.
        \(probes.isEmpty ? "" : "\nCAPABILITY PROBES (same prompt, temperature 0):" + probes)

        Score how much of the reference model's capability this step retains (0-100; 100 = indistinguishable). Weigh answer correctness and instruction-following over wording differences. \
        Then choose a verdict: "continue" (keep walking down the ladder), "stop" (quality has fallen off a cliff — smaller steps are not worth producing)\(canRetry ? ", or \"retry\" (re-quantize this same step with protective overrides that should recover quality for a small size cost)" : "").
        \(canRetry ? fmtHelp : "")

        Reply with JSON:
        {"score": <0-100>, "verdict": "continue|stop\(canRetry ? "|retry" : "")", "summary": "<one or two sentences a non-expert understands>"\(canRetry ? ", \"retry\": {\"quant\": \"\(step.quant)\", \"token_embedding_type\": null, \"output_tensor_type\": null, \"overrides\": [], \"group_size\": null}" : "")}
        """
    }

    public static func finalReport(model: SourceModel, hardware: Hardware, budgetGB: Double, context: Int, results: [(LadderStep, StepMetrics)]) -> String {
        let rows = results.map { step, m -> String in
            var parts = ["\(step.label): \(Fmt.bytes(m.sizeBytes))", "fit=\(m.fit?.rawValue ?? "unknown")"]
            if let t = m.top1 { parts.append(String(format: "same-top-token %.1f%%", t)) }
            if let k = m.kld { parts.append(String(format: "KLD %.5f", k)) }
            if let p = m.perplexity { parts.append(String(format: "ppl %.3f", p)) }
            if let s = m.aiScore { parts.append(String(format: "capability score %.0f", s)) }
            if let s = m.tokensPerSecond { parts.append(String(format: "%.0f tok/s", s)) }
            return parts.joined(separator: ", ")
        }.joined(separator: "\n")
        return """
        The quantization ladder for \(model.name) (\(Fmt.params(model.paramCount)) params) is finished. Pick the single best file for this user.

        Machine: \(hardware.chip), \(Int(hardware.ramGB.rounded())) GB. Memory budget: \(String(format: "%.0f", budgetGB)) GB with a \(context)-token context.

        RESULTS (largest to smallest)
        \(rows)

        Prefer the highest-quality step whose fit is "comfortable"; accept "tight" only if quality is clearly better and say what the user gives up. Never recommend a "tooBig" step.

        Reply with JSON:
        {"recommended": "<step label>", "headline": "<one sentence, plain language>", "reasoning": "<2-3 sentences with the numbers that drove the choice>", "tips": ["<short practical tip>", "<short practical tip>"]}
        """
    }

    public static func calibration(model: SourceModel, focus: String) -> String {
        """
        Write calibration text for computing a quantization importance matrix for the model "\(model.name)" (\(model.architecture)). \
        Focus: \(focus.isEmpty ? "general" : focus). \
        Produce about 1,800 words of highly varied, realistic material that exercises what this model will be used for: mixed natural-language prose, a multi-turn chat, step-by-step reasoning, at least two code snippets in different languages, a table or JSON sample, some arithmetic, and a paragraph in two other major languages. \
        Output only the calibration text itself — no title, no commentary. (For this request, ignore the JSON-only rule.)
        """
    }
}

public enum AIPlanner {
    /// Converts an AI plan into validated ladder steps.
    public static func ladder(from plan: AIPlan, model: SourceModel, target: ModelFormat? = nil, fallback: [LadderStep]) -> [LadderStep] {
        let format: ModelFormat = target ?? (model.format == .gguf ? .gguf : .mlx)
        var out: [LadderStep] = []
        for s in plan.steps {
            guard let opt = QuantCatalog.option(s.quant.trimmingCharacters(in: .whitespaces), format: format) else { continue }
            guard !out.contains(where: { $0.quant == opt.key }) else { continue }
            var step = LadderStep(option: opt, enabled: s.enabled ?? true)
            step.fromAI = true
            if let r = s.rationale, !r.isEmpty { step.rationale = r }
            apply(s, to: &step)
            out.append(step)
        }
        guard !out.isEmpty else { return fallback }
        // Keep un-mentioned catalog steps available but switched off.
        for f in fallback where !out.contains(where: { $0.quant == f.quant }) {
            var off = f; off.enabled = false; out.append(off)
        }
        return out.sorted { $0.bpw > $1.bpw }
    }

    /// Models sometimes answer with globs or regex fragments; reduce them to a plain substring.
    static func cleanPattern(_ raw: String) -> String? {
        var p = raw.trimmingCharacters(in: .whitespaces)
        for junk in ["^", "$", "\\"] { p = p.replacingOccurrences(of: junk, with: "") }
        var changed = true
        while changed {
            changed = false
            for edge in [".*", "*"] {
                if p.hasPrefix(edge) { p.removeFirst(edge.count); changed = true }
                if p.hasSuffix(edge) { p.removeLast(edge.count); changed = true }
            }
        }
        guard p.count >= 2, !p.contains("*"), !p.contains("="), !p.contains(" "), !p.contains("-") else { return nil }
        return p
    }

    public static func apply(_ s: AIPlan.Step, to step: inout LadderStep) {
        if step.format == .gguf {
            let valid = Set(QuantCatalog.ggufTensorTypes)
            if let t = s.tokenEmbeddingType?.lowercased(), valid.contains(t) { step.tokenEmbeddingType = t }
            if let t = s.outputTensorType?.lowercased(), valid.contains(t) { step.outputTensorType = t }
            step.overrides = (s.overrides ?? []).compactMap { o in
                guard let t = o.type?.lowercased(), valid.contains(t), let p = cleanPattern(o.pattern) else { return nil }
                // llama-quantize treats patterns as regular expressions; pass a literal.
                var literal = NSRegularExpression.escapedPattern(for: p)
                if p.range(of: #"^blk\.\d+$"#, options: .regularExpression) != nil { literal += "\\." }
                return TensorOverride(pattern: literal, type: t)
            }
        } else {
            if let g = s.groupSize, [16, 32, 64, 128].contains(g) { step.groupSize = g }
            step.overrides = (s.overrides ?? []).compactMap { o in
                let bits = o.bits ?? Double(o.type ?? "")
                guard let b = bits, b >= 2, b <= 16, var p = cleanPattern(o.pattern) else { return nil }
                if p.range(of: #"^layers\.\d+$"#, options: .regularExpression) != nil { p += "." }
                return TensorOverride(pattern: p, type: String(Int(b)))
            }
        }
    }
}
