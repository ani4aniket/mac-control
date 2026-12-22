// Removes Mac Ctrl. Everything goes to the Trash, so a mistake can be undone until it is emptied.
import AppKit
import ServiceManagement

extension Model {
    func askToUninstall() {
        guard busy.isEmpty else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Uninstall Mac Ctrl?"
        a.informativeText = "Your phone and Telegram won't be able to reach this Mac. The app moves to the Trash.\n\nYour setup stays, so you can install it again later. Tailscale, Homebrew and Claude Code stay too."
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "Also delete my setup: sign-in, Telegram bot and logs"
        let cancel = a.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        a.addButton(withTitle: "Uninstall").hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertSecondButtonReturn else { return }
        let everything = a.suppressionButton?.state == .on
        perform("uninstall") {
            if let failure = uninstall(app: Bundle.main.bundleURL, everything: everything) { return failure }
            DispatchQueue.main.async { Permission.forgetAsking(); NSApp.terminate(nil) }
            return nil
        }
    }
}

/// Returns what went wrong, or nil. Without `everything`, the services are only switched off and their settings kept.
func uninstall(app: URL, everything: Bool) -> String? {
    func trash(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return true }
        return (try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)) != nil
    }
    let services = [Service.telegram, .keepAwake, .keepDisplay, .dashboard]
    for s in services { s.stop(stayOff: true) }
    if let s = services.first(where: { $0.loaded }) { return "\(s.label) didn't stop, so nothing was removed. Try again." }
    #if !PREVIEW
    let net = Tailnet.read()
    if everything, net.dashboardLink?.hasSuffix(".ts.net") == true { Tailnet.run(["serve", "--https=443", "off"]) }
    #endif
    // The app goes first: if macOS refuses, the setup is still complete.
    guard trash(app.path) else { return "macOS didn't let the app move to the Trash. Quit it and drag it there in Finder. Your setup is still here." }
    var left: [String] = []
    if everything {
        for path in services.map(\.plist) + ["\(home)/.mac-control", "\(home)/.tg-agent"] where !trash(path) { left.append((path as NSString).lastPathComponent) }
    }
    #if !PREVIEW
    try? SMAppService.mainApp.unregister()
    for key in ["folders", "foldersBuild"] { UserDefaults.standard.removeObject(forKey: key) }  // the permissions go too
    if let id = Bundle.main.bundleIdentifier {
        sh("/usr/bin/tccutil", ["reset", "All", id])  // otherwise its old switches stay in Privacy & Security
        if everything { UserDefaults.standard.removePersistentDomain(forName: id) }
    }
    #endif
    return left.isEmpty ? nil : "The app is removed, but these are still in your home folder: " + left.joined(separator: ", ")
}
