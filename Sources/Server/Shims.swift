import Foundation
import QuantizeCore

// Stand-ins for the few pieces of the Mac UI the stores reach for.

enum Theme {
    static let presets: [(name: String, unused: Void)] = ["Indigo", "Ocean", "Aurora", "Sunset", "Forest", "Graphite"].map { ($0, ()) }
    nonisolated(unsafe) static var sceneOn = false
    static func apply(_: String) {}
}

/// PDF text through poppler's `pdftotext`, when it is installed.
struct PDFDocument {
    let url: URL
    init?(url: URL) { self.url = url }
    var string: String? {
        guard let exe = ToolLocator.find("pdftotext") else { return nil }
        let p = Process(), out = Pipe()
        p.executableURL = exe; p.arguments = ["-enc", "UTF-8", url.path, "-"]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

enum NSWorkspace {
    static func reveal(_ path: String) { Wire.event("reveal", ["path": path]) }
}

enum SignIn {
    /// The desktop app cannot drive a terminal, so it says what to type.
    @MainActor static func open(_ kind: AIProviderKind, app: AppModel) {
        guard let cli = kind.cliName, ToolLocator.find(cli) != nil else { app.flash("\(kind.title) is not installed"); return }
        let args = kind == .claudeCode ? " auth login" : (kind == .codex ? " login" : "")
        app.flash("To sign in, run “\(cli)\(args)” in a terminal")
    }
}
