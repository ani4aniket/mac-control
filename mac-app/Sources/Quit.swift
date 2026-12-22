// Quit stops everything that belongs to Mac Ctrl. Opening the app again turns the same things back on.
import AppKit

private let stoppedKey = "stoppedByQuit"
private let everyService = [Service.telegram, .dashboard, .keepAwake, .keepDisplay]

/// The terminal the dashboard and the bot share. Both call it "main".
enum SharedTerminal {
    private static let session = ProcessInfo.processInfo.environment["MC_TMUX"] ?? "main"  // tests use a name of their own
    static var count: Int {
        let (rc, out) = sh("/usr/bin/env", ["tmux", "list-windows", "-t", "=" + session, "-F", "x"])
        return rc == 0 ? out.split(separator: "\n").count : 0
    }
    static func close() { sh("/usr/bin/env", ["tmux", "kill-session", "-t", "=" + session]) }
}

extension Model {
    func askToQuit() {
        guard busy.isEmpty else { return }
        let terminals = SharedTerminal.count
        let a = NSAlert()
        a.messageText = "Quit Mac Ctrl?"
        a.informativeText = "Everything it runs stops, so your phone and Telegram can't reach this Mac until you open Mac Ctrl here again."
            + (terminals == 0 ? "" : "\n\n" + (terminals == 1 ? "The shared terminal closes" : "\(terminals) shared terminals close") + ", and anything running in \(terminals == 1 ? "it" : "them") stops.")
        a.addButton(withTitle: "Quit")
        a.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        perform("quit", logs: logsFolder) {
            if let failure = stopEverything() { return failure }
            DispatchQueue.main.async { Permission.forgetAsking(); NSApp.terminate(nil) }
            return nil
        }
    }
}

/// Returns what went wrong, or nil. What was on is remembered, and stays off even if the Mac restarts, until the app opens.
func stopEverything() -> String? {
    let on = everyService.filter { $0.loaded }
    UserDefaults.standard.set(on.map(\.label), forKey: stoppedKey)
    let started = on.compactMap(\.pid).flatMap(descendants)  // a command sent from Telegram can outlive the bot
    for s in on { s.stop(stayOff: true) }
    SharedTerminal.close()
    for pid in started where kill(pid, 0) == 0 { kill(pid, SIGTERM) }
    let left = on.filter { $0.loaded }
    return left.isEmpty ? nil : "Not everything stopped, so Mac Ctrl is still open. Try again."
}

private func descendants(of pid: Int32) -> [Int32] {
    let children = sh("/usr/bin/pgrep", ["-P", String(pid)]).1.split(separator: "\n").compactMap { Int32($0) }
    return children + children.flatMap(descendants)
}

/// Whether Quit stopped this service, and it waits for the app to turn it on again.
func stoppedByQuit(_ s: Service) -> Bool { (UserDefaults.standard.stringArray(forKey: stoppedKey) ?? []).contains(s.label) }

/// The bot rests while the person connects it again. If the app closes meanwhile, the bot comes back when it opens.
func pauseBot() {
    guard Service.telegram.loaded else { return }
    UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: stoppedKey) ?? []) + [Service.telegram.label], forKey: stoppedKey)
    Service.telegram.stop()
}
func resumeBot() {
    guard stoppedByQuit(.telegram) else { return }
    _ = Service.telegram.start()
    UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: stoppedKey) ?? []).filter { $0 != Service.telegram.label }, forKey: stoppedKey)
}

/// Turns on again what Quit stopped. Anything the person had switched off stays off.
func startWhatQuitStopped() {
    for s in everyService where stoppedByQuit(s) { _ = s.start() }
    UserDefaults.standard.removeObject(forKey: stoppedKey)
}
