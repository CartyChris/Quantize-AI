import Foundation

// MARK: - NVIDIA kit
//
// CUDA, bitsandbytes training, vLLM, TensorRT-LLM and GPU containers cannot run on a Mac. This writes a folder that runs them on
// a Linux machine with an NVIDIA GPU (Resources/nvidia: train.py, Dockerfile, kit.sh), and can drive that machine over the
// user's own SSH setup. The app never sees a password or key: ssh runs in batch mode and fails rather than asking.

public struct NvidiaKitConfig: Codable, Hashable, Sendable {
    public var runName = "my-model"
    /// A Hugging Face id ("Qwen/Qwen2.5-7B-Instruct") or a local folder with full-precision Safetensors weights.
    public var baseModel = ""
    public var maxSeq = 2048
    public var epochs = 3.0
    public var learningRate = 1e-4
    public var rank = 16
    public var batch = 2
    public var fourBit = true
    public var flashAttention = false
    public var serveContext = 8192
    public init() {}
}

public enum NvidiaKit {
    static func matches(_ s: String, _ p: String) -> Bool { s.range(of: "^(?:\(p))$", options: .regularExpression) != nil }

    /// Why this base cannot be trained or served on a CUDA machine, or nil when it can.
    public static func problem(with base: String) -> String? {
        if base.isEmpty { return "Choose the original model: its Hugging Face name, or a folder with its Safetensors files." }
        if matches(base, #"[A-Za-z0-9][\w.-]*/[\w.-]+"#) { return nil }
        let dir = URL(fileURLWithPath: (base as NSString).expandingTildeInPath)
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("config.json")), let c = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            return base.lowercased().hasSuffix(".gguf") ? "GGUF files can’t be trained with CUDA PyTorch. Enter the original model’s Hugging Face name." : "That is neither a Hugging Face name (owner/model) nor a folder with a model in it."
        }
        if c["quantization"] != nil || c["quantization_config"] != nil { return "This copy is already quantized, and CUDA can’t read MLX’s format. Enter the original model’s Hugging Face name." }
        return nil
    }

    /// Writes the kit. `dataset` is a folder holding train.jsonl and valid.jsonl; nil makes a serve-only kit.
    public static func export(_ c: NvidiaKitConfig, dataset: URL?, to parent: URL) throws -> URL {
        let fm = FileManager.default
        guard let src = Engines.resources?.appendingPathComponent("nvidia"), fm.fileExists(atPath: src.path) else { throw QAIError("The NVIDIA kit files are missing from this copy of Quantize AI.") }
        guard matches(c.runName, "[a-z0-9][a-z0-9_.-]{0,40}") else { throw QAIError("Use a short name with lowercase letters, numbers and dashes.") }
        if let p = problem(with: c.baseModel) { throw QAIError(p) }
        let dir = parent.appendingPathComponent("nvidia-kit-\(c.runName)", isDirectory: true)
        let mine = dir.appendingPathComponent("kit.env")
        if fm.fileExists(atPath: dir.path), !fm.fileExists(atPath: mine.path) { throw QAIError("\(dir.path) already exists and is not a kit. Choose another name.") }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Only the files this writes are replaced; results in out/ from an earlier run stay.
        for f in ["train.py", "Dockerfile", "kit.sh", "README.md"] {
            let to = dir.appendingPathComponent(f)
            try? fm.removeItem(at: to)
            try fm.copyItem(at: src.appendingPathComponent(f), to: to)
        }
        for f in ["data", "base"] { try? fm.removeItem(at: dir.appendingPathComponent(f)) }
        if let dataset {
            try fm.createDirectory(at: dir.appendingPathComponent("data"), withIntermediateDirectories: true)
            for f in ["train.jsonl", "valid.jsonl"] { try fm.copyItem(at: dataset.appendingPathComponent(f), to: dir.appendingPathComponent("data/\(f)")) }
        }
        let local = !matches(c.baseModel, #"[A-Za-z0-9][\w.-]*/[\w.-]+"#)
        if local { try fm.copyItem(at: URL(fileURLWithPath: (c.baseModel as NSString).expandingTildeInPath).resolvingSymlinksInPath(), to: dir.appendingPathComponent("base")) }
        let env: [(String, String)] = [
            ("RUN_NAME", c.runName), ("BASE_MODEL", local ? "/kit/base" : c.baseModel), ("LOCAL_BASE", local ? "1" : ""),
            ("MAX_SEQ", "\(c.maxSeq)"), ("EPOCHS", "\(c.epochs)"), ("LR", "\(c.learningRate)"), ("LORA_RANK", "\(c.rank)"), ("BATCH", "\(c.batch)"),
            ("LOAD_4BIT", c.fourBit ? "1" : "0"), ("FLASH_ATTN", c.flashAttention ? "1" : "0"), ("SERVE_CTX", "\(c.serveContext)"),
        ]
        try (env.map { "\($0.0)='\($0.1)'" }.joined(separator: "\n") + "\n").write(to: mine, atomically: true, encoding: .utf8)
        return dir
    }

    /// Runs the kit's training script on this Mac with the real data and a tiny throwaway model.
    public static func rehearse(_ c: NvidiaKitConfig, dataset: URL, customPython: String? = nil) async throws -> String {
        if let p = problem(with: c.baseModel) { throw QAIError(p) }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("qai-rehearsal-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let o = try await LabEngine.run(["--rehearse", "--base", (c.baseModel as NSString).expandingTildeInPath, "--data", dataset.path, "--out", out.path, "--max-seq", "\(c.maxSeq)"], script: "nvidia/train.py", customPython: customPython)
        guard o["event"] as? String == "done" else { throw QAIError("The rehearsal stopped early.") }
        return "Rehearsal passed: your data loaded, and training, saving and merging all ran on a tiny stand-in model. This checks the recipe, not the GPU."
    }
}

/// The user's own NVIDIA machine, reached the way they already reach it.
public struct NvidiaHost: Sendable {
    public let host: String
    public let kit: URL
    let run: String
    public var remoteDir: String { "quantize-ai-kits/\(run)" }

    public init(host: String, kit: URL) throws {
        // A leading dash would be read as an ssh option.
        guard NvidiaKit.matches(host, #"[A-Za-z0-9_][A-Za-z0-9_.-]*(@[A-Za-z0-9_][A-Za-z0-9_.-]*)?"#) else { throw QAIError("Enter a host as you would after “ssh”: a name from your SSH config, or user@address.") }
        self.host = host; self.kit = kit
        run = String(kit.lastPathComponent.dropFirst("nvidia-kit-".count))
    }

    static let options = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=20"]
    /// QAI_SSH_DIR lets tests stand in for ssh and scp.
    static func tool(_ name: String) -> URL {
        #if os(Windows)
        let dir = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\OpenSSH"
        #else
        let dir = "/usr/bin"
        #endif
        return URL(fileURLWithPath: ProcessInfo.processInfo.environment["QAI_SSH_DIR"] ?? dir).appendingPathComponent(Platform.exe(name))
    }

    private func explain(_ r: ProcessResult) -> QAIError {
        let text = r.combined.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("Permission denied") { return QAIError("\(host) did not accept your SSH key. Make sure “ssh \(host)” works in Terminal without a password.") }
        if text.contains("Host key verification failed") { return QAIError("This Mac has not met \(host) before. Run “ssh \(host)” once in Terminal and check its fingerprint.") }
        let fails = text.split(separator: "\n").filter { $0.hasPrefix("FAIL") }.map { $0.dropFirst(5) }
        return QAIError(fails.isEmpty ? "\(host): " + (text.isEmpty ? "exit \(r.exitCode)" : String(text.suffix(500))) : fails.joined(separator: "\n"))
    }

    /// Runs `./kit.sh <command>` on the machine. `command` is always one of the app's own words.
    @discardableResult
    public func sh(_ command: String, handle: ProcessHandle? = nil, onLine: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let r = try await ProcessRunner.run(Self.tool("ssh"), args: Self.options + ["--", host, "cd \(remoteDir) && ./kit.sh \(command)"], handle: handle) { l, _ in onLine?(l) }
        guard r.exitCode == 0 else { throw explain(r) }
        return r.stdout
    }

    public func upload() async throws {
        let m = try await ProcessRunner.run(Self.tool("ssh"), args: Self.options + ["--", host, "mkdir -p \(remoteDir) && rm -rf \(remoteDir)/data \(remoteDir)/base"])
        guard m.exitCode == 0 else { throw explain(m) }
        let items = try FileManager.default.contentsOfDirectory(at: kit, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != "out" && !$0.lastPathComponent.hasPrefix(".") }
        let r = try await ProcessRunner.run(Self.tool("scp"), args: Self.options + ["-r", "-p", "--"] + items.map(\.path) + ["\(host):\(remoteDir)/"])
        guard r.exitCode == 0 else { throw explain(r) }
    }

    /// Starts training (it survives a dropped connection) and follows it. Returns held-out loss before and after.
    public func train(emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> (before: Double, after: Double) {
        try await sh("train") { emit(.log($0)) }
        return try await follow(emit: emit)
    }

    public func follow(emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> (before: Double, after: Double) {
        let done = Box<(Double, Double)?>(nil), failure = Box<String?>(nil)
        let end = try? await sh("logs train") { line in
            guard let r = line.range(of: "QAI {"), let o = try? JSONSerialization.jsonObject(with: Data(line[line.index(before: r.upperBound)...].utf8)) as? [String: Any] else { return }
            func n(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
            switch o["event"] as? String {
            case "train": emit(.progress(n("step") / max(1, n("of")), String(format: "Step %.0f of %.0f, loss %.3f", n("step"), n("of"), n("loss"))))
            case "log": emit(.log(o["message"] as? String ?? ""))
            case "error": failure.value = o["message"] as? String
            case "done": done.value = (n("loss_before"), n("loss_after"))
            default: break
            }
        }
        try Task.checkCancellation()
        if let d = done.value { return d }
        if let f = failure.value { throw QAIError(f) }
        throw QAIError(end == nil ? "The connection to \(host) dropped. Training carries on there; choose Reconnect to follow it again." : "Training stopped without finishing. Its log is in the Activity console.")
    }

    /// Copies the trained, merged model back to this Mac.
    public func fetch(into folder: URL) async throws -> URL {
        let dst = folder.appendingPathComponent("\(run)-trained", isDirectory: true)
        guard !FileManager.default.fileExists(atPath: dst.path) else { throw QAIError("\(dst.lastPathComponent) is already in your models folder. Rename or remove it first.") }
        let size = try await ProcessRunner.run(Self.tool("ssh"), args: Self.options + ["--", host, "du -sk \(remoteDir)/out/merged | cut -f1"])
        guard size.exitCode == 0, let kb = Int64(size.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw QAIError("There is no trained model on \(host) yet.") }
        let free = Disk.freeBytes(at: folder)
        guard free > kb * 1024 + 2_000_000_000 else { throw QAIError("The model is \(Fmt.bytes(kb * 1024)) and this Mac has \(Fmt.bytes(free)) free.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appendingPathComponent(".\(dst.lastPathComponent).partial", isDirectory: true)
        try? FileManager.default.removeItem(at: part)
        let r = try await ProcessRunner.run(Self.tool("scp"), args: Self.options + ["-r", "--", "\(host):\(remoteDir)/out/merged", part.path])
        guard r.exitCode == 0 else { try? FileManager.default.removeItem(at: part); throw explain(r) }
        try FileManager.default.moveItem(at: part, to: dst)
        return dst
    }

    /// Makes the server on that machine reachable at 127.0.0.1:<port> here. Runs until `handle` is cancelled.
    public func tunnel(port: Int, handle: ProcessHandle) async throws {
        let r = try await ProcessRunner.run(Self.tool("ssh"), args: Self.options + ["-o", "ExitOnForwardFailure=yes", "-N", "-L", "127.0.0.1:\(port):127.0.0.1:8000", "--", host], handle: handle)
        throw explain(r)
    }
}
