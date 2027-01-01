import Foundation

public struct LlamaTools: Sendable {
    public let quantize: URL
    public let server: URL?
    public let imatrix: URL?
    public let perplexity: URL?
    public let origin: String
}

public struct MLXRuntime: Sendable, Equatable {
    public let python: URL
    public let version: String
    public let origin: String
    public let hasTorch: Bool
}

/// Locates the bundled engines (llama.cpp tools, the MLX sidecar) and manages the optional MLX runtime.
public enum Engines {
    public static var appSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("QuantizeAI", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The app's Resources folder (or `QAI_RESOURCES` when running the CLI from a checkout).
    public static var resources: URL? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["QAI_RESOURCES"], fm.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        if let r = Bundle.main.resourceURL, fm.fileExists(atPath: r.appendingPathComponent("qai_mlx.py").path) { return r }
        // SwiftPM build products: walk up to the package root.
        var dir = URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent("Resources")
            if fm.fileExists(atPath: candidate.appendingPathComponent("qai_mlx.py").path) { return candidate }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    public static var mlxScript: URL? { resources?.appendingPathComponent("qai_mlx.py") }
    public static var sceneLibrary: URL? { resources.map { $0.appendingPathComponent("Scenes.metallib") }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }
    public static var bundledCalibration: URL? { resources?.appendingPathComponent("calibration.txt") }
    public static var convertScript: URL? {
        guard let u = resources?.appendingPathComponent("llama/convert_hf_to_gguf.py"), FileManager.default.fileExists(atPath: u.path) else { return nil }
        return u
    }

    // MARK: llama.cpp

    public static func llama() -> LlamaTools? {
        let fm = FileManager.default
        var dirs: [(URL, String)] = []
        if let r = resources { dirs.append((r.appendingPathComponent("bin"), "Bundled llama.cpp")) }
        if let env = ProcessInfo.processInfo.environment["QAI_LLAMA_BIN"] { dirs.append((URL(fileURLWithPath: env), "Custom llama.cpp")) }
        dirs.append((appSupport.appendingPathComponent("bin"), "Installed llama.cpp"))
        dirs.append((ToolLocator.home.appendingPathComponent(".unsloth/llama.cpp/build/bin"), "Unsloth Studio llama.cpp"))
        dirs.append((URL(fileURLWithPath: "/opt/homebrew/bin"), "Homebrew llama.cpp"))
        dirs.append((URL(fileURLWithPath: "/usr/local/bin"), "System llama.cpp"))
        #if !os(macOS)
        if let found = ToolLocator.find("llama-quantize") { dirs.append((found.deletingLastPathComponent(), "llama.cpp on PATH")) }
        #endif
        for (dir, origin) in dirs {
            let q = dir.appendingPathComponent(Platform.exe("llama-quantize"))
            guard fm.isExecutableFile(atPath: q.path) else { continue }
            func opt(_ n: String) -> URL? {
                let u = dir.appendingPathComponent(Platform.exe(n))
                return fm.isExecutableFile(atPath: u.path) ? u : nil
            }
            return LlamaTools(quantize: q, server: opt("llama-server"), imatrix: opt("llama-imatrix"), perplexity: opt("llama-perplexity"), origin: origin)
        }
        return nil
    }

    // MARK: MLX runtime

    public static var ownVenv: URL { appSupport.appendingPathComponent("mlx-runtime", isDirectory: true) }

    private static let mlxLock = NSLock()
    private static var mlxCache: MLXRuntime?

    public static func cachedMLX() -> MLXRuntime? { mlxLock.lock(); defer { mlxLock.unlock() }; return mlxCache }

    public static func detectMLX(customPython: String? = nil, refresh: Bool = false) async -> MLXRuntime? {
        if !refresh, let c = cachedMLX() { return c }
        var candidates: [(URL, String)] = []
        if let c = customPython, !c.isEmpty { candidates.append((URL(fileURLWithPath: (c as NSString).expandingTildeInPath), "Custom Python")) }
        candidates.append((Platform.venvPython(ownVenv), "Quantize AI runtime"))
        candidates.append((Platform.venvPython(ToolLocator.home.appendingPathComponent(".unsloth/studio/unsloth_studio")), "Unsloth Studio runtime"))
        for name in ["python3.13", "python3.12", "python3.11", "python3", "python"] {
            if let u = ToolLocator.find(name) { candidates.append((u, "System Python")) }
        }
        for (py, origin) in candidates where FileManager.default.isExecutableFile(atPath: py.path) {
            let code = "import mlx_lm,importlib.util as u;print('QAI',mlx_lm.__version__,int(bool(u.find_spec('torch'))))"
            guard let r = try? await ProcessRunner.run(py, args: ["-c", code]), r.exitCode == 0,
                  let line = r.stdout.split(separator: "\n").first(where: { $0.hasPrefix("QAI ") }) else { continue }
            let parts = line.split(separator: " ")
            guard parts.count >= 3 else { continue }
            let rt = MLXRuntime(python: py, version: String(parts[1]), origin: origin, hasTorch: parts[2] == "1")
            mlxLock.withLock { mlxCache = rt }
            return rt
        }
        mlxLock.withLock { mlxCache = nil }
        return nil
    }

    /// Creates a private Python environment with mlx-lm. Uses the bundled or system `uv`.
    public static func installMLX(torch: Bool = false, onLine: @escaping @Sendable (String) -> Void) async throws -> MLXRuntime {
        let fm = FileManager.default
        let venv = ownVenv
        let uv = [resources?.appendingPathComponent(Platform.exe("bin/uv")), ToolLocator.find("uv")].compactMap { $0 }.first { fm.isExecutableFile(atPath: $0.path) }
        let py = Platform.venvPython(venv)
        if let uv {
            onLine("Creating Python environment with uv…")
            let a = try await ProcessRunner.run(uv, args: ["venv", "--python", "3.12", "--allow-existing", venv.path]) { l, _ in onLine(l) }
            guard a.exitCode == 0 else { throw QAIError("Could not create the Python environment.\n\(a.stderr.suffix(600))") }
            onLine("Installing mlx-lm (this downloads about 150 MB)…")
            let b = try await ProcessRunner.run(uv, args: ["pip", "install", "--python", py.path, "mlx-lm", "numpy", "tqdm", "pyyaml", "requests"] + (torch ? ["torch", "sentencepiece"] : [])) { l, _ in onLine(l) }
            guard b.exitCode == 0 else { throw QAIError("Could not install mlx-lm.\n\(b.stderr.suffix(600))") }
        } else {
            guard let sys = ["python3.13", "python3.12", "python3.11", "python3.10"].compactMap({ ToolLocator.find($0) }).first else {
                throw QAIError("Python 3.10 or newer is required for MLX. Install uv (https://docs.astral.sh/uv) or Python from python.org, then try again.")
            }
            onLine("Creating Python environment…")
            let a = try await ProcessRunner.run(sys, args: ["-m", "venv", venv.path]) { l, _ in onLine(l) }
            guard a.exitCode == 0 else { throw QAIError("Could not create the Python environment.\n\(a.stderr.suffix(600))") }
            onLine("Installing mlx-lm…")
            let b = try await ProcessRunner.run(py, args: ["-m", "pip", "install", "--upgrade", "mlx-lm", "numpy", "tqdm", "pyyaml", "requests"] + (torch ? ["torch", "sentencepiece"] : [])) { l, _ in onLine(l) }
            guard b.exitCode == 0 else { throw QAIError("Could not install mlx-lm.\n\(b.stderr.suffix(600))") }
        }
        guard let rt = await detectMLX(refresh: true) else { throw QAIError("mlx-lm was installed but could not be loaded.") }
        return rt
    }
}
