import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// The few places where macOS, Linux and Windows differ.
public enum Platform {
    /// "llama-quantize" → "llama-quantize.exe" on Windows.
    public static func exe(_ name: String) -> String {
        #if os(Windows)
        return name + ".exe"
        #else
        return name
        #endif
    }

    public static func venvPython(_ venv: URL) -> URL {
        #if os(Windows)
        return venv.appendingPathComponent("Scripts/python.exe")
        #else
        return venv.appendingPathComponent("bin/python")
        #endif
    }

    /// Ends a process that ignored terminate(). On Windows terminate() is already final.
    static func forceKill(_ p: Process) {
        #if !os(Windows)
        kill(p.processIdentifier, SIGKILL)
        #endif
    }

    static func terminate(pid: Int32) {
        #if os(Windows)
        if let h = OpenProcess(DWORD(PROCESS_TERMINATE), false, DWORD(pid)) { TerminateProcess(h, 1); CloseHandle(h) }
        #else
        kill(pid, SIGTERM)
        #endif
    }

    /// Whether a process is still going. One that belongs to somebody else counts as going on Windows, where it can't be opened.
    static func isRunning(pid: Int32) -> Bool {
        #if os(Windows)
        guard let h = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else { return GetLastError() == DWORD(ERROR_ACCESS_DENIED) }
        defer { CloseHandle(h) }
        var code: DWORD = 0
        return GetExitCodeProcess(h, &code) && code == 259   // STILL_ACTIVE
        #else
        return kill(pid, 0) == 0
        #endif
    }

    /// Moves a file or folder to the Trash (on Windows, to a Trash folder of the app's own).
    public static func trash(_ url: URL) {
        #if os(macOS)
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        #else
        let fm = FileManager.default
        #if os(Linux)
        if let gio = ToolLocator.find("gio") {
            let p = Process(); p.executableURL = gio; p.arguments = ["trash", "--", url.path]
            if (try? p.run()) != nil { p.waitUntilExit(); if p.terminationStatus == 0 { return } }
        }
        #endif
        let bin = Engines.appSupport.appendingPathComponent("Trash", isDirectory: true)
        try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try? fm.moveItem(at: url, to: bin.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(url.lastPathComponent)"))
        #endif
    }
}

#if !canImport(Security)
/// API keys on Linux and Windows: a secrets file only this user can read (a 0700 folder and 0600 file on Linux;
/// on Windows it sits in the user's own AppData, which other accounts cannot read). It is not encrypted.
enum SecretsFile {
    private static let lock = NSLock()
    private static var dir: URL { Engines.appSupport.appendingPathComponent("secrets", isDirectory: true) }
    private static var file: URL { dir.appendingPathComponent("secrets.json") }

    static func read() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    static func set(_ value: String, for account: String) {
        var all = read()
        all[account] = value.isEmpty ? nil : value
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // The folder is closed to others first, so the file is never readable by them, not even while being replaced.
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        guard let d = try? JSONEncoder().encode(all), (try? d.write(to: file, options: .atomic)) != nil else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
#endif

#if canImport(FoundationNetworking)
/// FoundationNetworking has no `URLSession.bytes(for:)`; this gives the app the part it uses: the reply line by line.
struct LineBytes { let lines: AsyncThrowingStream<String, Error> }

private final class LineDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var head: CheckedContinuation<URLResponse, Error>?
    var sink: AsyncThrowingStream<String, Error>.Continuation?

    func wait(_ c: CheckedContinuation<URLResponse, Error>) { lock.withLock { head = c } }
    private func takeHead() -> CheckedContinuation<URLResponse, Error>? { lock.withLock { let h = head; head = nil; return h } }

    func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        takeHead()?.resume(returning: response)
        completionHandler(.allow)
    }

    func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive data: Data) {
        pending.append(data)
        while let nl = pending.firstIndex(of: 0x0A) {
            let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self).trimmingCharacters(in: .newlines)
            pending = Data(pending[pending.index(after: nl)...])
            if !line.isEmpty { sink?.yield(line) }
        }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        if !pending.isEmpty { sink?.yield(String(decoding: pending, as: UTF8.self)); pending = Data() }
        takeHead()?.resume(throwing: error ?? URLError(.badServerResponse))
        sink?.finish(throwing: error)
    }
}

extension URLSession {
    func bytes(for request: URLRequest) async throws -> (LineBytes, URLResponse) {
        let delegate = LineDelegate()
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        let lines = AsyncThrowingStream<String, Error> { c in
            delegate.sink = c
            c.onTermination = { _ in task.cancel(); session.finishTasksAndInvalidate() }
        }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in delegate.wait(c); task.resume() }
        } onCancel: { task.cancel() }
        return (LineBytes(lines: lines), response)
    }
}
#endif
