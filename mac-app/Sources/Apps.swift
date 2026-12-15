// macOS 27.3 and later let people choose which apps Mac Control may click and type in, instead of all of them.
// macOS answers for each app, so nothing has to be remembered here.
import AppKit
import ApplicationServices

enum Control {
    /// May Mac Control click and type in this app? Before 27.3 it was all or nothing.
    static func allows(_ bundle: String) -> Bool {
        #if PREVIEW
        if let pretend = ProcessInfo.processInfo.environment["MC_APPS"] { return pretend.split(separator: ",").contains { $0 == bundle } }
        #endif
        if #available(macOS 27.3, *) { return trusted(bundle as CFString) }
        return AXIsProcessTrusted()
    }
    static var allowsAny: Bool {
        #if PREVIEW
        if ProcessInfo.processInfo.environment["MC_APPS"] != nil { return true }
        #endif
        return AXIsProcessTrusted()
    }
    static var allowsAll: Bool {
        #if PREVIEW
        if ProcessInfo.processInfo.environment["MC_APPS"] != nil { return false }
        #endif
        if #available(macOS 27.3, *) { return trusted(kAXTrustedCheckTargetAllApplications) }
        return AXIsProcessTrusted()
    }
    @available(macOS 27.3, *)
    private static func trusted(_ target: CFString) -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: target] as CFDictionary)
    }

    /// The names of the chosen apps, among those installed or running.
    static func chosen() -> [String] {
        var apps: [String: String] = [:]
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular { if let id = a.bundleIdentifier { apps[id] = a.localizedName } }
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", home + "/Applications"]
        let found = folders.flatMap { f in (try? FileManager.default.contentsOfDirectory(atPath: f))?.map { f + "/" + $0 } ?? [] }
        for path in found + ["/System/Library/CoreServices/Finder.app"] where path.hasSuffix(".app") {
            if let id = Bundle(path: path)?.bundleIdentifier, apps[id] == nil { apps[id] = ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
        }
        return apps.filter { allows($0.key) }.map(\.value).sorted()
    }

    /// The app that would get a click at this point, or the one in front, which gets the typing.
    static func target(_ point: CGPoint?) -> NSRunningApplication? {
        guard let point else { return NSWorkspace.shared.frontmostApplication }
        _ = NSApplication.shared
        let height = NSScreen.screens.first?.frame.height ?? 0  // AppKit counts from the bottom
        let number = NSWindow.windowNumber(at: NSPoint(x: point.x, y: height - point.y), belowWindowWithWindowNumber: 0)
        guard number > 0, let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(number)) as? [[String: Any]],
              let pid = list.first?[kCGWindowOwnerPID as String] as? pid_t else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    /// For the dashboard and the bot, before they click or type: {"allowed":false,"app":"Notes"}. Allowed if unsure, macOS decides in the end.
    static func report(_ args: [String]) -> String {
        var point: CGPoint?
        if args.count == 2, let x = Double(args[0]), let y = Double(args[1]) { point = CGPoint(x: x, y: y) }
        var answer: [String: Any] = ["allowed": true, "app": ""]
        if !allowsAll, let app = target(point), let id = app.bundleIdentifier { answer = ["allowed": allows(id), "app": app.localizedName ?? id] }
        return (try? JSONSerialization.data(withJSONObject: answer, options: .sortedKeys)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func names(_ n: [String]) -> String { Folders.names(n.count > 4 ? Array(n.prefix(3)) + ["\(n.count - 3) more"] : n) }
}
