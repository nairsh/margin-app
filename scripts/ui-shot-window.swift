import AppKit
import CoreGraphics
import ImageIO
import CryptoKit

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--digest" {
    let url = URL(fileURLWithPath: CommandLine.arguments[2])
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let bytes = image.dataProvider?.data else { exit(1) }
    print(SHA256.hash(data: bytes as Data).map { String(format: "%02x", $0) }.joined())
    exit(0)
}

// No Accessibility permission is needed. Screen Recording permission is required for CGWindowList
// inspection/capture of window contents; screencapture reports its own failure if it is unavailable.
guard CommandLine.arguments.count == 3, let pid = Int32(CommandLine.arguments[1]) else { exit(2) }
let ready = CommandLine.arguments[2]
let deadline = Date().addingTimeInterval(30)
var activated = false
while Date() < deadline {
    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow" {
        fputs("Unlock the Mac desktop before capturing. loginwindow is active; macOS cannot capture app windows in this state.\n", stderr)
        exit(1)
    }
    // NSRunningApplication can be nil before Launch Services registers a freshly exec'd binary.
    guard kill(pid, 0) == 0 else {
        fputs("Margin exited before its window was ready.\n", stderr)
        exit(1)
    }
    if !activated, FileManager.default.fileExists(atPath: ready),
       let url = NSRunningApplication(processIdentifier: pid)?.bundleURL {
        // Ask Launch Services to foreground this exact app bundle before inspecting its visible window.
        let activate = Process()
        activate.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        activate.arguments = ["-a", url.path]
        try activate.run()
        activate.waitUntilExit()
        activated = true
    }
    if let signal = try? String(contentsOfFile: ready, encoding: .utf8),
       let number = signal.split(separator: " ").last.flatMap({ UInt32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
       let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
       let window = windows.first(where: { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowNumber as String] as? UInt32) == number }),
       let bounds = window[kCGWindowBounds as String] as? NSDictionary,
       let rect = CGRect(dictionaryRepresentation: bounds), rect.width == 1222, rect.height == 816 {
        print(number)
        exit(0)
    }
    Thread.sleep(forTimeInterval: 0.1)
}
fputs("Timed out waiting for Margin's ready 1222×816 pt window.\n", stderr)
fputs("Readiness signal: \((try? String(contentsOfFile: ready, encoding: .utf8)) ?? "missing")\n", stderr)
fputs("Active: \(String(describing: NSWorkspace.shared.frontmostApplication?.localizedName)); capture app active: \(String(describing: NSRunningApplication(processIdentifier: pid)?.isActive))\n", stderr)
if let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] {
    for window in windows where (window[kCGWindowOwnerPID as String] as? Int32) == pid {
        fputs("Owned window: \(window)\n", stderr)
    }
}
exit(1)
