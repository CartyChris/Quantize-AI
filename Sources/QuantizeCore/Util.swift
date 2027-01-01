import Foundation

// MARK: - Errors

public struct QAIError: LocalizedError, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
    public var description: String { message }
}

// MARK: - Formatting

public enum Fmt {
    public static func bytes(_ n: Int64) -> String {
        let d = Double(n)
        if d >= 1e9 { return String(format: d >= 1e10 ? "%.1f GB" : "%.2f GB", d / 1e9) }
        if d >= 1e6 { return String(format: "%.0f MB", d / 1e6) }
        if d >= 1e3 { return String(format: "%.0f KB", d / 1e3) }
        return "\(n) B"
    }

    public static func gb(_ n: Int64) -> Double { Double(n) / 1e9 }

    public static func params(_ n: Int64) -> String {
        let d = Double(n)
        if d >= 1e9 { return String(format: d >= 1e10 ? "%.0fB" : "%.1fB", d / 1e9) }
        if d >= 1e6 { return String(format: "%.0fM", d / 1e6) }
        if d >= 1e3 { return String(format: "%.0fK", d / 1e3) }
        return "\(n)"
    }

    public static func duration(_ s: Double) -> String {
        if s < 1 { return String(format: "%.0f ms", s * 1000) }
        if s < 60 { return String(format: "%.1fs", s) }
        let m = Int(s) / 60, r = Int(s) % 60
        if m < 60 { return "\(m)m \(r)s" }
        return "\(m / 60)h \(m % 60)m"
    }

    /// A time estimate, rounded so it doesn't pretend to be exact: "40s", "3m", "1h 20m".
    public static func roughly(_ s: Double) -> String {
        if s < 55 { return "\(max(5, Int((s / 5).rounded()) * 5))s" }
        let m = Int((s / 60).rounded())
        return m < 60 ? "\(m)m" : "\(m / 60)h \((m % 60) / 5 * 5)m"
    }

    public static func safeName(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let mapped = s.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        var out = String(mapped)
        while out.contains("--") { out = out.replacingOccurrences(of: "--", with: "-") }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
    }
}

// MARK: - Process running

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public var combined: String { stdout + (stderr.isEmpty ? "" : "\n" + stderr) }
}

/// A cancellable handle to a running child process.
public final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var _cancelled = false

    public init() {}

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    func attach(_ p: Process) {
        lock.lock(); process = p; let c = _cancelled; lock.unlock()
        if c { p.terminate() }
    }

    public func cancel() {
        lock.lock(); _cancelled = true; let p = process; lock.unlock()
        guard let p, p.isRunning else { return }
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
            if p.isRunning { Platform.forceKill(p) }
        }
    }
}

private final class LineAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var full = Data()
    private var pending = Data()
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

    func append(_ d: Data) {
        lock.lock()
        full.append(d)
        // Scan only the new bytes: rescanning what is already pending made one long line cost the square of its length.
        var lines: [String] = []
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var start = 0
            for i in 0..<raw.count where raw[i] == 0x0A || raw[i] == 0x0D {
                pending.append(contentsOf: raw[start..<i])
                start = i + 1
                if !pending.isEmpty, let s = String(data: pending, encoding: .utf8) ?? String(data: pending, encoding: .isoLatin1) { lines.append(s) }
                pending.removeAll(keepingCapacity: true)
            }
            pending.append(contentsOf: raw[start...])
        }
        lock.unlock()
        if let onLine { for l in lines { onLine(l) } }
    }

    func flush() {
        lock.lock()
        let rest = pending; pending = Data()
        lock.unlock()
        if !rest.isEmpty, let s = String(data: rest, encoding: .utf8), let onLine { onLine(s) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(data: full, encoding: .utf8) ?? String(decoding: full, as: UTF8.self)
    }
}

public enum ProcessRunner {
    /// Runs a process to completion, streaming lines as they arrive.
    @discardableResult
    public static func run(
        _ exe: URL,
        args: [String],
        env: [String: String]? = nil,
        cwd: URL? = nil,
        stdin: String? = nil,
        handle: ProcessHandle? = nil,
        onLine: (@Sendable (_ line: String, _ isStderr: Bool) -> Void)? = nil
    ) async throws -> ProcessResult {
        let handle = handle ?? ProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessResult, Error>) in
                let p = Process()
                p.executableURL = exe
                p.arguments = args
                #if os(Windows)
                // A .cmd shim is run by cmd.exe, which would read commands out of an argument. Run its script with node instead.
                if ["cmd", "bat"].contains(exe.pathExtension.lowercased()) {
                    let shim = (try? String(contentsOf: exe, encoding: .utf8)) ?? ""
                    let folder = exe.deletingLastPathComponent()
                    if let js = shim.firstMatch(#""%(?:~dp0|dp0%)\\?([^"]*\.[cm]?js)""#), let node = ToolLocator.find("node") {
                        p.executableURL = node
                        p.arguments = [folder.appendingPathComponent(js).path] + args
                    } else if let native = shim.firstMatch(#""%(?:~dp0|dp0%)\\?(node_modules[^"]*\.exe)""#) {
                        p.executableURL = folder.appendingPathComponent(native)
                    } else if args.contains(where: { $0.unicodeScalars.contains(where: { "&|<>^%\"\r\n".unicodeScalars.contains($0) }) }) {
                        cont.resume(throwing: QAIError("\(exe.lastPathComponent) is a batch file, which cannot be given this text safely. Install the .exe version."))
                        return
                    }
                }
                #endif
                p.environment = env ?? ToolLocator.environment()
                if let cwd { p.currentDirectoryURL = cwd }
                let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
                p.standardOutput = outPipe
                p.standardError = errPipe
                p.standardInput = stdin != nil ? inPipe : FileHandle.nullDevice

                let outAcc = LineAccumulator(onLine: onLine.map { f in { f($0, false) } })
                let errAcc = LineAccumulator(onLine: onLine.map { f in { f($0, true) } })

                // Not waitUntilExit(): off the main thread it can miss the exit of a short-lived process and block forever.
                let exited = DispatchSemaphore(value: 0)
                p.terminationHandler = { _ in exited.signal() }
                do { try p.run() } catch {
                    cont.resume(throwing: QAIError("Could not launch \(exe.lastPathComponent): \(error.localizedDescription)"))
                    return
                }
                handle.attach(p)

                if let stdin {
                    DispatchQueue.global().async {
                        let fh = inPipe.fileHandleForWriting
                        try? fh.write(contentsOf: Data(stdin.utf8))
                        try? fh.close()
                    }
                }

                let group = DispatchGroup()
                for (pipe, acc) in [(outPipe, outAcc), (errPipe, errAcc)] {
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let fh = pipe.fileHandleForReading
                        while true {
                            let d = fh.availableData
                            if d.isEmpty { break }
                            acc.append(d)
                        }
                        acc.flush()
                        group.leave()
                    }
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    exited.wait()
                    _ = group.wait(timeout: .now() + 5)
                    if handle.isCancelled {
                        cont.resume(throwing: CancellationError())
                    } else {
                        cont.resume(returning: ProcessResult(exitCode: p.terminationStatus, stdout: outAcc.text, stderr: errAcc.text))
                    }
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }
}

// MARK: - Sandboxed code checks

/// Runs model-written code against a teacher-written test: no network, no writes outside a scratch folder,
/// no reads from the user's home, and a hard time limit.
public enum CodeCheck {
    public struct Outcome: Sendable { public let passed: Bool; public let output: String }

    /// Why code cannot be run safely here, or nil when it can. Model-written code never runs outside a sandbox.
    public static var unavailable: String? {
        #if os(macOS)
        return nil
        #elseif os(Linux)
        return bubblewrap.problem
        #else
        return "Running AI-written code is turned off on Windows: there is no sandbox for it here, and it is never run without one."
        #endif
    }

    #if os(Linux)
    /// bwrap, tried once: some systems install it but forbid unprivileged sandboxes.
    private static let bubblewrap: (path: URL?, problem: String?) = {
        guard let exe = ToolLocator.find("bwrap") else { return (nil, "Running AI-written code needs bubblewrap. Install it (the “bubblewrap” package) and restart. It is never run without a sandbox.") }
        let p = Process(); p.executableURL = exe; p.arguments = ["--unshare-all", "--ro-bind", "/", "/", "true"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (nil, "bubblewrap could not be started, so AI-written code will not be run.") }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? (exe, nil) : (nil, "bubblewrap cannot create a sandbox on this system (unprivileged user namespaces may be disabled), so AI-written code will not be run.")
    }()
    #endif

    /// A real interpreter. /usr/bin/python3 is a launcher stub that must spawn another process, which the sandbox forbids.
    private static func interpreter(js: Bool) async -> URL? {
        if js { return ToolLocator.find("node") }
        if let m = await Engines.detectMLX() { return m.python }
        for n in ["python3.13", "python3.12", "python3.11", "python3.10", "python3"] {
            for d in ToolLocator.searchDirs where (d != "/usr/bin" || !isMac) && FileManager.default.isExecutableFile(atPath: "\(d)/\(n)") { return URL(fileURLWithPath: "\(d)/\(n)") }
        }
        return nil
    }

    #if os(macOS)
    private static let isMac = true
    #else
    private static let isMac = false
    #endif

    public static func extractCode(_ text: String, languages: Set<String>) -> String? {
        var blocks: [(String, String)] = [], lang = "", buf: [String] = [], inCode = false
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if inCode { blocks.append((lang, buf.joined(separator: "\n"))); buf = []; inCode = false }
                else { inCode = true; lang = t.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased() }
            } else if inCode { buf.append(line) }
        }
        if inCode, !buf.isEmpty { blocks.append((lang, buf.joined(separator: "\n"))) }
        if blocks.isEmpty { return text.contains("def ") || text.contains("function ") ? text : nil }
        let match = blocks.filter { languages.contains($0.0) || $0.0.isEmpty }
        return (match.isEmpty ? nil : match.map(\.1).joined(separator: "\n\n"))
    }

    public static func run(answer: String, test: String, language: String, timeout: TimeInterval = 12) async -> Outcome? {
        let js = ["js", "javascript", "node", "ts"].contains(language.lowercased())
        guard let code = extractCode(answer, languages: js ? ["js", "javascript", "node", "ts", "typescript"] : ["python", "py", "python3"]) else {
            return Outcome(passed: false, output: "No code block in the answer.")
        }
        guard unavailable == nil else { return nil }
        // nil = nothing can run it here, which is not the student's fault.
        guard let exe = await interpreter(js: js) else { return nil }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("qai-check-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent(js ? "check.js" : "check.py")
        guard (try? (code + "\n\n" + test + "\n").write(to: file, atomically: true, encoding: .utf8)) != nil else { return Outcome(passed: false, output: "Could not stage the check.") }
        var real = exe.resolvingSymlinksInPath()
        // Python from Homebrew and python.org starts a second program inside its own framework, which the sandbox refuses. Start that one directly.
        let inner = real.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Python.app/Contents/MacOS/Python")
        if !js, fm.isExecutableFile(atPath: inner.path) { real = inner }
        let flags = js ? [] : ["-I", "-B"]
        #if os(macOS)
        // The interpreter itself may live under the home folder (nvm, uv); allow only its own installation.
        let home = ToolLocator.home.path
        let roots = Set([exe, exe.resolvingSymlinksInPath()].map { $0.deletingLastPathComponent().deletingLastPathComponent().path })
        let allow = roots.map { "(allow file-read* (subpath \"\($0)\"))" }.joined()
        let scratch = dir.resolvingSymlinksInPath().path.replacingOccurrences(of: "/var/", with: "/private/var/").replacingOccurrences(of: "/private/private/", with: "/private/")
        let profile = """
        (version 1)(allow default)(deny network*)(deny file-write*)(deny file-read* (subpath "\(home)"))\(allow)\
        (allow file-read* file-write* (subpath "\(scratch)"))(allow file-write* (literal "/dev/null"))(deny process-exec*)\(Set([exe.path, real.path]).map { "(allow process-exec (literal \"\($0)\"))" }.joined())
        """
        let launcher = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        let args = ["-p", profile, real.path] + flags + [file.path]
        #elseif os(Linux)
        guard let launcher = bubblewrap.path else { return nil }
        let scratch = dir.resolvingSymlinksInPath().path, home = ToolLocator.home.path
        // No network, everything read-only, the home folder absent; only the scratch folder can be written.
        var args = ["--unshare-all", "--die-with-parent", "--new-session"]
        for p in ["/usr", "/bin", "/sbin", "/lib", "/lib32", "/lib64", "/etc/ld.so.cache", "/etc/alternatives"] { args += ["--ro-bind-try", p, p] }
        for f in Set([exe.path, real.path]) {
            let root = URL(fileURLWithPath: f).deletingLastPathComponent().deletingLastPathComponent().path
            // Only the interpreter's own installation: never the whole home folder or disk.
            let bind = root == "/" || (home + "/").hasPrefix(root + "/") ? f : root
            args += ["--ro-bind-try", bind, bind]
        }
        args += ["--proc", "/proc", "--dev", "/dev", "--bind", scratch, scratch, "--remount-ro", "/dev", "--remount-ro", "/", "--chdir", scratch, "--", real.path] + flags + [file.path]
        #else
        return nil
        #endif
        #if os(macOS) || os(Linux)
        let handle = ProcessHandle()
        let watchdog = Task { try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9)); if !Task.isCancelled { handle.cancel() } }
        defer { watchdog.cancel() }
        do {
            let r = try await ProcessRunner.run(launcher, args: args, env: ["PATH": "/usr/bin:/bin", "HOME": scratch, "TMPDIR": scratch], cwd: dir, handle: handle)
            let text = r.exitCode == 0 ? r.stdout : r.combined
            let reason = text.split(separator: "\n").last { $0.contains("Error") || $0.contains("rror:") }.map(String.init)
            return Outcome(passed: r.exitCode == 0, output: r.exitCode == 0 ? String(text.suffix(200)) : (reason ?? String(text.suffix(400))))
        } catch { return Outcome(passed: false, output: "Timed out after \(Int(timeout)) seconds.") }
        #endif
    }
}

// MARK: - Tool discovery

public enum ToolLocator {
    private static let lock = NSLock()
    private static var cache: [String: URL?] = [:]

    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    public static var searchDirs: [String] {
        #if os(Windows)
        let env = ProcessInfo.processInfo.environment, h = home.path
        let local = env["LOCALAPPDATA"] ?? "\(h)\\AppData\\Local", roaming = env["APPDATA"] ?? "\(h)\\AppData\\Roaming"
        return ["\(h)\\.local\\bin", "\(roaming)\\npm", "\(h)\\.bun\\bin", "\(h)\\.cargo\\bin", "\(h)\\.lmstudio\\bin", "\(local)\\Programs\\Ollama"]
            + ["313", "312", "311", "310"].map { "\(local)\\Programs\\Python\\Python\($0)" }
        #else
        let h = home.path
        var dirs = [
            "\(h)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(h)/.claude/local",
            "\(h)/.opencode/bin", "\(h)/.bun/bin", "\(h)/.cargo/bin", "\(h)/.npm-global/bin",
            "\(h)/.volta/bin", "\(h)/.lmstudio/bin", "\(h)/bin",
        ]
        // nvm: newest node version first
        let nvm = "\(h)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            for v in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
                dirs.append("\(nvm)/\(v)/bin")
            }
        }
        dirs += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return dirs
        #endif
    }

    #if os(Windows)
    private static let pathSeparator = ";"
    #else
    private static let pathSeparator = ":"
    #endif

    private static func searchPath(_ env: [String: String]) -> [String] {
        (env.first { $0.key.uppercased() == "PATH" }?.value ?? "").split(separator: Character(pathSeparator)).map(String.init)
    }

    /// Environment for child processes: the app's own plus a PATH that GUI apps normally lack.
    public static func environment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let existing = searchPath(env)
        var seen = Set<String>(), merged: [String] = []
        for d in existing + searchDirs where !seen.contains(d) { seen.insert(d); merged.append(d) }
        for k in env.keys where k != "PATH" && k.uppercased() == "PATH" { env.removeValue(forKey: k) }
        env["PATH"] = merged.joined(separator: pathSeparator)
        // Never leak a nested agent session into child CLIs.
        for k in env.keys where k == "CLAUDECODE" || k.hasPrefix("CLAUDE_CODE_") || k.hasPrefix("CLAUDE_AGENT_SDK") { env.removeValue(forKey: k) }
        for (k, v) in extra { env[k] = v }
        return env
    }

    public static func find(_ name: String) -> URL? {
        lock.lock()
        if let hit = cache[name] { lock.unlock(); return hit }
        lock.unlock()
        var found: URL?
        let fm = FileManager.default
        #if os(Windows)
        let names = [name + ".exe", name + ".cmd"]
        #else
        let names = [name]
        #endif
        search: for d in searchPath(ProcessInfo.processInfo.environment) + searchDirs {
            for n in names where fm.isExecutableFile(atPath: "\(d)/\(n)") { found = URL(fileURLWithPath: "\(d)/\(n)"); break search }
        }
        lock.lock(); cache[name] = found; lock.unlock()
        return found
    }

    public static func resetCache() { lock.lock(); cache.removeAll(); lock.unlock() }
}

// MARK: - JSON helpers

/// Decodes an array, skipping elements a model got wrong instead of rejecting the whole reply.
@propertyWrapper
public struct Lossy<T: Decodable>: Decodable {
    public var wrappedValue: [T]
    public init(wrappedValue: [T]) { self.wrappedValue = wrappedValue }
    private struct Maybe: Decodable { let v: T?; init(from d: Decoder) throws { v = try? T(from: d) } }
    public init(from decoder: Decoder) throws {
        wrappedValue = try decoder.singleValueContainer().decode([Maybe].self).compactMap(\.v)
    }
}

public enum JSONExtract {
    /// Finds the first balanced top-level JSON object in free-form model output.
    public static func firstObject(in text: String) -> String? {
        let chars = Array(text.unicodeScalars)
        var i = 0
        while i < chars.count {
            if chars[i] == "{" {
                var depth = 0, inStr = false, esc = false, j = i
                while j < chars.count {
                    let c = chars[j]
                    if inStr {
                        if esc { esc = false } else if c == "\\" { esc = true } else if c == "\"" { inStr = false }
                    } else {
                        if c == "\"" { inStr = true }
                        else if c == "{" { depth += 1 }
                        else if c == "}" {
                            depth -= 1
                            if depth == 0 {
                                var s = String.UnicodeScalarView()
                                s.append(contentsOf: chars[i...j])
                                let candidate = String(s)
                                if let d = candidate.data(using: .utf8), (try? JSONSerialization.jsonObject(with: d)) != nil {
                                    return candidate
                                }
                                break
                            }
                        }
                    }
                    j += 1
                }
            }
            i += 1
        }
        return nil
    }

    public static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        guard let obj = firstObject(in: text), let data = obj.data(using: .utf8) else {
            throw QAIError("The AI reply did not contain valid JSON.")
        }
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        do { return try dec.decode(T.self, from: data) }
        catch let DecodingError.keyNotFound(k, _) { throw QAIError("The AI reply was missing “\(k.stringValue)”.") }
        catch is DecodingError { throw QAIError("The AI reply had an unexpected shape.") }
    }
}

/// Compiled patterns. Progress lines and tensor names are matched thousands of times with the same few patterns, and compiling one costs far more than using it.
private enum Patterns {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var made: [String: NSRegularExpression] = [:]
    static func get(_ p: String) -> NSRegularExpression? {
        lock.lock(); defer { lock.unlock() }
        if let r = made[p] { return r }
        guard let r = try? NSRegularExpression(pattern: p, options: []) else { return nil }
        if made.count > 400 { made.removeAll() }
        made[p] = r
        return r
    }
}

public extension String {
    func firstMatch(_ pattern: String, group: Int = 1) -> String? {
        guard let re = Patterns.get(pattern) else { return nil }
        let ns = self as NSString
        guard let m = re.firstMatch(in: self, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > group else { return nil }
        let r = m.range(at: group)
        return r.location == NSNotFound ? nil : ns.substring(with: r)
    }

    func lastMatch(_ pattern: String, group: Int = 1) -> String? {
        guard let re = Patterns.get(pattern) else { return nil }
        let ns = self as NSString
        guard let m = re.matches(in: self, range: NSRange(location: 0, length: ns.length)).last, m.numberOfRanges > group else { return nil }
        let r = m.range(at: group)
        return r.location == NSNotFound ? nil : ns.substring(with: r)
    }
}

/// Keeps the Mac from going to sleep while long work runs. The display may still turn off. Released when the last job ends.
/// On Linux and Windows it only counts the jobs: Foundation has no such call there, and the computer follows its own power settings.
public final class KeepAwake: @unchecked Sendable {
    public static let shared = KeepAwake()
    private let lock = NSLock()
    private var jobs = 0
    private var token: NSObjectProtocol?
    #if os(macOS)
    public var isHolding: Bool { lock.withLock { token != nil } }
    #else
    public var isHolding: Bool { lock.withLock { jobs > 0 } }
    #endif

    public func begin(_ reason: String) {
        lock.withLock {
            jobs += 1
            #if os(macOS)
            if token == nil { token = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason) }
            #endif
        }
    }
    public func end() {
        lock.withLock {
            jobs = max(0, jobs - 1)
            #if os(macOS)
            if jobs == 0, let t = token { ProcessInfo.processInfo.endActivity(t); token = nil }
            #endif
        }
    }
}

public enum Disk {
    public static func freeBytes(at url: URL) -> Int64 {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/", probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        #if os(macOS)
        let v = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
        #else
        return ((try? FileManager.default.attributesOfFileSystem(forPath: probe.path))?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        #endif
    }

    public static func size(of url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)[.size] as? Int64) ?? 0
        }
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let f as URL in e {
                let v = try? f.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
            }
        }
        return total
    }
}
