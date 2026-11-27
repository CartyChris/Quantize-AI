import AppKit
import CoreGraphics

// usage: swift shot.swift <output.png> <pid> [waitSeconds]   — captures the largest window of exactly that process
let out = CommandLine.arguments[1], pid = Int(CommandLine.arguments[2])!
let settle = CommandLine.arguments.count > 3 ? Double(CommandLine.arguments[3]) ?? 1 : 1
let title = CommandLine.arguments.count > 4 ? CommandLine.arguments[4] : nil
Thread.sleep(forTimeInterval: settle)
guard let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { exit(1) }
var best: (CGWindowID, CGFloat)?
for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
    let a = (b["Width"] ?? 0) * (b["Height"] ?? 0), t = w[kCGWindowName as String] as? String ?? ""
    if let title, !t.contains(title) { continue }
    if a > 40000, a > (best?.1 ?? 0) { best = (w[kCGWindowNumber as String] as! CGWindowID, a) }
}
guard let best else { print("no window"); exit(1) }
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "-o", "-l", "\(best.0)", out]
try p.run(); p.waitUntilExit()
