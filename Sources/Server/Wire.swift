import Foundation
#if os(Windows)
import ucrt
#elseif os(Linux)
import Glibc
#endif

/// The protocol's side of stdout. The real stdout is kept for the protocol alone and file descriptor 1 is pointed
/// at stderr, so a stray print anywhere (or a child process) cannot corrupt the stream.
enum Wire {
    nonisolated(unsafe) private static let out: UnsafeMutablePointer<FILE> = {
        #if os(Windows)
        let saved = _dup(1); _ = _dup2(2, 1)
        return _fdopen(saved, "wb")!
        #else
        let saved = dup(1); _ = dup2(2, 1)
        return fdopen(saved, "wb")!
        #endif
    }()
    private static let lock = NSLock()
    private static let asked = NSLock()
    nonisolated(unsafe) private static var answers: [String: (DispatchSemaphore, Bool)] = [:]
    nonisolated(unsafe) private static var nextConfirm = 0
    nonisolated(unsafe) private static var closed = false

    static func start() { _ = out }

    static func data(_ object: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func line(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        data.withUnsafeBytes { _ = fwrite($0.baseAddress, 1, $0.count, out) }
        _ = fputc(10, out)
        _ = fflush(out)
    }

    static func send(_ object: [String: Any]) { if let d = data(object) { line(d) } }
    static func event(_ name: String, _ body: Any) { send(["event": name, "data": body]) }

    /// Asks the person and waits. Only the thread reading stdin can deliver the answer, so this may block the main one.
    static func confirm(_ title: String, _ message: String, _ action: String) -> Bool {
        asked.lock()
        if closed { asked.unlock(); return false }
        nextConfirm += 1
        let id = "c\(nextConfirm)", gate = DispatchSemaphore(value: 0)
        answers[id] = (gate, false)
        asked.unlock()
        event("confirm", ["id": id, "title": title, "message": message, "action": action])
        gate.wait()
        asked.lock(); defer { asked.unlock() }
        return answers.removeValue(forKey: id)?.1 ?? false
    }

    static func answer(_ id: String, _ value: Bool) {
        asked.lock(); defer { asked.unlock() }
        guard let a = answers[id] else { return }
        answers[id] = (a.0, value)
        a.0.signal()
    }

    /// stdin closed: nobody can say yes any more.
    static func close() {
        asked.lock(); defer { asked.unlock() }
        closed = true
        answers.values.forEach { $0.0.signal() }
    }
}
