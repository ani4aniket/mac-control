// "Fix it": goes along the whole way from a phone to this dashboard and repairs what it can. The dashboard and the bot run
// (see Trouble.swift), Tailscale runs and is connected, the dashboard is shared, and its link answers the way a phone asks. It stops only where a person has to do
// something, says exactly what, and goes on by itself once that is done.
import AppKit
import Foundation

/// The one thing a person has to do now.
struct Need: Equatable {
    var title: String, detail: String
    static let allowSharing = "Allow sharing once"
    var button = "Continue"
    var fix = Fix.repair
    var state = Tailnet.State.on   // when this changes, the person did it
    var services = false           // about the dashboard or the bot, so it goes away when they work
}

enum LinkTest: Equatable { case works, certificate, unreachable }

/// What the repair can do to this Mac. Tests put a pretend one in its place.
struct Hands {
    var read: () -> Tailnet = { .read() }
    var taken: () -> Set<Int> = { Tailnet.sharedPorts() }
    var run: ([String], Double) -> (Int32, String) = { Tailnet.run($0, timeout: $1) }
    var openApp: () -> Bool = {
        guard let app = Tailnet.app else { return false }
        DispatchQueue.main.async { NSWorkspace.shared.open(app) }
        return true
    }
    var openPage: (URL) -> Void = { u in DispatchQueue.main.async { NSWorkspace.shared.open(u) } }
    var hasAddress: () -> Bool = { Tailnet.hasAddress() }
    var services: ((String) -> Void) -> Need? = { repairServices(say: $0) }
    var home: () -> Bool = { Lan.read().works }
    var test: (Tailnet) -> LinkTest = { $0.testLink() }
    var wait: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }
}

/// Slow: not for the main thread. `share` is false when the dashboard was never shared, or for repairs that shouldn't do it.
/// Returns nil when there is nothing left to do here.
func repairConnection(_ h: Hands = Hands(), share: Bool, say: (String) -> Void) -> Need? {
    func until(_ seconds: Int, _ ready: () -> Bool) -> Bool {
        for i in 0...seconds { if ready() { return true }; if i < seconds { h.wait(1) } }
        return false
    }
    func page(_ out: String) -> URL? {
        out.range(of: #"https://login\.tailscale\.com/[A-Za-z0-9/?=&_.%-]+"#, options: .regularExpression).flatMap { URL(string: String(out[$0])) }
    }
    func site(_ path: String) -> URL { URL(string: "https://login.tailscale.com/admin/" + path)! }

    // 1. The dashboard runs, and the bot if there is one
    if let n = h.services(say) { return n }

    // 2. Tailscale is here, runs and is connected
    var t = h.read()
    if t.state == .missing && h.home() { return nil }  // used on the home network only
    if t.state == .missing { return Need(title: "Install Tailscale", detail: "It connects your phone to this Mac privately.", button: "Install Tailscale", fix: .getTailscale, state: .missing) }
    if t.state != .on {
        var opened = false
        if [.silent, .off, .starting, .signedOut].contains(t.state) { say("Opening Tailscale…"); opened = h.openApp() }
        if [.silent, .starting].contains(t.state) { _ = until(15) { t = h.read(); return ![.silent, .starting].contains(t.state) } }
        var said = ""
        if t.state == .off || t.state == .signedOut && !opened {
            say("Connecting Tailscale…")
            said = h.run(["up"], 15).1
            if let p = page(said) { h.openPage(p) }
            _ = until(page(said) == nil ? 8 : 0) { t = h.read(); return t.state == .on }
        }
        switch t.state {
        case .on: break
        case _ where h.hasAddress() && [.off, .silent].contains(t.state):
            return Need(title: "Tailscale may be here twice", detail: "One copy seems to be connected, but not the one Mac Ctrl can use. Quit every Tailscale, delete the copy you don't need, then open the other one.", button: "Check again", state: t.state)
        case .signedOut:
            return Need(title: "Sign in to Tailscale", detail: "Use the same account as on your phone. Mac Ctrl goes on by itself after that.", button: "Open Tailscale", state: .signedOut)
        case .unapproved:
            h.openPage(site("machines"))
            return Need(title: "Tailscale waits for approval", detail: "On the page that just opened, whoever manages the account has to approve this Mac. Mac Ctrl goes on by itself after that.", button: "Check again", state: .unapproved)
        case .otherUser:
            return Need(title: t.trouble.0, detail: t.trouble.1, button: "Check again", state: .otherUser)
        case .off:
            return Need(title: "Connect Tailscale", detail: "It is open but not connected. Choose Connect in its menu. Mac Ctrl goes on by itself after that.", button: "Try again", state: .off)
        default:
            return !opened
                ? Need(title: "Tailscale doesn't run", detail: "It is on this Mac without its app. Start it the way you installed it, or install the app.", button: "Install the app", fix: .getTailscale, state: t.state)
                : Need(title: "Tailscale doesn't answer", detail: "If it asks for something, allow it. If not, restart it. Other things that use it stop for a moment.", button: "Restart Tailscale", fix: .restartTailscale, state: t.state)
        }
    }

    // 3. It is shared. Never in the place of another app.
    if t.dashboardLink == nil {
        guard share else { return nil }
        say("Sharing the dashboard…")
        let taken = h.taken()
        guard let port = [443, 8443, 10000].first(where: { !taken.contains($0) }) else {
            return Need(title: "Other apps use this Mac's addresses", detail: "Stop sharing one of them in Tailscale (ports 443, 8443 or 10000), then continue.")
        }
        let (rc, out) = h.run(["serve", "--bg", "--yes", "--https=\(port)", String(dashboardURL.port!)], 25)
        if let p = page(out), rc != 0 || !until(3, { t = h.read(); return t.dashboardLink != nil }) {
            h.openPage(p)
            return Need(title: Need.allowSharing, detail: "Accept on the Tailscale page that just opened. Mac Ctrl goes on by itself after that.")
        }
        guard until(5, { t = h.read(); return t.dashboardLink != nil }) else {
            let why = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("Warning") } ?? ""
            return Need(title: "Tailscale couldn't share it", detail: why.isEmpty ? "It gave no reason. Try again, or update Tailscale." : "It said: \(why.prefix(160))", button: "Try again")
        }
    }

    // 4. Its link works. The first time, Tailscale has to get a certificate.
    say("Testing the link…")
    var result = h.test(t)
    for _ in 0..<3 where result == .certificate && t.https { say("Waiting for the link's certificate…"); h.wait(8); result = h.test(t) }
    if result == .certificate {
        guard t.https else {
            h.openPage(site("dns"))
            return Need(title: "Turn on HTTPS in Tailscale", detail: "On the page that just opened, choose Enable HTTPS near the bottom. You do this once. Then continue.")
        }
        return Need(title: "The link isn't ready yet", detail: "Its certificate can take a few minutes. Then test it again.", button: "Test again")
    }
    return nil  // "unreachable" is no proof: not every Mac can call its own Tailscale address
}

extension Tailnet {
    /// A Tailscale address on this Mac means that some copy of it is connected, whatever the others say.
    static func hasAddress() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        for i in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let a = i?.pointee, let addr = a.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET), String(cString: a.ifa_name).hasPrefix("utun") else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if ip >> 22 == 0x6440_0000 >> 22 { return true }  // 100.64.0.0/10
        }
        return false
    }

    /// Asks for the dashboard by its link, the way a phone does.
    func testLink() -> LinkTest {
        guard let l = dashboardLink, let u = URL(string: l), let name = u.host, !ip.isEmpty else { return .unreachable }
        let (rc, out) = sh("/usr/bin/curl", ["-s", "-o", "/dev/null", "-m", "25", "--noproxy", "*", "--resolve", "\(name):\(u.port ?? 443):\(ip)", "-w", "%{http_code}", l + "/api/health"], timeout: 30)
        if rc == 0 && out.hasSuffix("200") { return .works }
        return [35, 51, 58, 60].contains(rc) ? .certificate : .unreachable
    }
}

extension Model {
    private static let agreed = "sharedOnce"   // the dashboard has been shared before

    /// `servicesOnly` is for repairs nobody asked for: it never touches Tailscale or opens anything.
    func repair(share: Bool = false, servicesOnly: Bool = false) {
        guard !busy.contains("repair") else { return }
        let ok = share || UserDefaults.standard.bool(forKey: Model.agreed)
        busy.insert("repair"); problem = nil; problemLogs = nil; need = nil; linkTest = nil; fixAnswer = nil; step = "Checking…"
        Task.detached(priority: .userInitiated) {
            let say = { (text: String) in DispatchQueue.main.async { self.step = text } }
            let need = servicesOnly ? repairServices(onlyOn: true, say: say) : repairConnection(share: ok, say: say)
            let s = Snapshot.read(), test = need == nil && s.net.dashboardLink != nil ? s.net.testLink() : nil
            await MainActor.run {
                self.busy.remove("repair"); self.step = ""; self.need = need; self.linkTest = test
                if need == nil && !servicesOnly && s.reach.ok { self.fixAnswer = "Everything that is set up works." }
                self.snap = s; self.onChange?(s); self.noticed(s)
            }
        }
    }

    /// After each look at the Mac: forget what is done, and go on if the person did their part.
    func noticed(_ s: Snapshot) {
        if s.net.dashboardLink != nil && !UserDefaults.standard.bool(forKey: Model.agreed) { UserDefaults.standard.set(true, forKey: Model.agreed) }
        if (s.net.phoneSignedIn || s.lan.phoneSignedIn) && !phoneConnected { phoneConnected = true }  // the last step of the Setup guide
        // The dashboard or bot keeps failing: repair it without being asked, because the person may be far away.
        let failing = s.dashboard == .waiting || s.dashboard == .on && !s.dashboardAnswering || s.telegram == .waiting
        if !failing { failingSince = nil } else if failingSince == nil { failingSince = Date() }
        if let f = failingSince, Date().timeIntervalSince(f) > 50, Date().timeIntervalSince(repairedAt) > 3600, busy.isEmpty, need == nil {
            repairedAt = Date(); repair(servicesOnly: true); return
        }
        // Sharing is on by default: as soon as it can work, and only the first time. Someone who turned it off keeps it off.
        if Model.sharesNow(s, before: UserDefaults.standard.bool(forKey: Model.agreed)), !sharedByItself, busy.isEmpty, need == nil {
            sharedByItself = true; repair(share: true); return
        }
        guard let n = need, busy.isEmpty else { return }
        if n.services { if !failing && s.dashboardAnswering && s.hasTools { need = nil }; return }
        if n.title == Need.allowSharing && s.net.dashboardLink != nil { need = nil; repair(); return }
        if n.title == Need.allowSharing { shareQuietly() }
        if s.net.state != n.state { need = nil; if n.state != .on && s.net.state != .missing { repair() } }
    }

    nonisolated static func sharesNow(_ s: Snapshot, before: Bool) -> Bool {
        !before && s.inApplications && s.dashboardInstalled && s.dashboardAnswering && s.net.state == .on && s.net.dashboardLink == nil
    }

    /// Tailscale's page is open. Asks again every 15 seconds, without opening it again, so accepting there is enough.
    private func shareQuietly() {
        guard abs(askedToShare.timeIntervalSinceNow) > 15, !askingToShare else { return }
        askedToShare = Date(); askingToShare = true
        Task.detached {
            let taken = Tailnet.sharedPorts()
            if let port = [443, 8443, 10000].first(where: { !taken.contains($0) }) { _ = Tailnet.run(["serve", "--bg", "--yes", "--https=\(port)", String(dashboardURL.port!)], timeout: 25) }
            await MainActor.run { self.askingToShare = false }
        }
    }

    func restartTailscale() {
        guard let app = Tailnet.app, busy.isEmpty else { return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle(url: app)?.bundleIdentifier ?? "")
        busy.insert("repair"); need = nil; step = "Restarting Tailscale…"
        running.forEach { $0.terminate() }
        Task {
            for _ in 0..<20 where running.contains(where: { !$0.isTerminated }) { try? await Task.sleep(nanoseconds: 500_000_000) }
            NSWorkspace.shared.open(app)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            busy.remove("repair"); repair()
        }
    }

    /// For asking someone for help. No names, accounts or addresses.
    func copyReport() {
        let s = snap
        Task.detached(priority: .userInitiated) {
            let text = Tailnet.report(s)
            await MainActor.run { self.copyPlain(text, as: "report") }
        }
    }
}

extension Tailnet {
    static func report(_ s: Snapshot?) -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var lines = ["Mac Ctrl \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"), macOS \(v.majorVersion).\(v.minorVersion)"]
        for c in all {
            let (rc, out) = run(c, ["status", "--json"], 8), j = json(out)
            // only known lines: others can hold names
            let note = out.split(separator: "\n").first { $0.hasPrefix("Warning") || $0.lowercased().contains("failed") || $0.contains("rror") && !$0.contains("\"") }.map(String.init) ?? ""
            lines.append("\(c.replacingOccurrences(of: home, with: "~")): \(j["BackendState"] as? String ?? "no answer") \((j["Version"] as? String ?? "").prefix { $0 != "-" }) exit \(rc) \(note.replacingOccurrences(of: home, with: "~").prefix(160))")
        }
        if all.isEmpty { lines.append("No Tailscale found") }
        lines.append("Tailscale address on this Mac: \(hasAddress() ? "yes" : "no")")
        let tools = AppleTools.trouble()
        lines.append("Apple's tools: \(tools.missing ? tools.cause?.rawValue ?? "missing" : "ok"), Homebrew: \(tool("brew") == nil ? "no" : "yes"), tmux: \(tool("tmux") == nil ? "no" : "yes"), cliclick: \(tool("cliclick") == nil ? "no" : "yes"), AI: \(AI.chosen.rawValue)\(AI.chosen.filledIn ? "" : " (not set up)"), Claude: \(tool("claude") == nil ? "no" : "yes"), Whisper: \(Voice.ready ? "yes" : "no"), administrator: \(isAdmin ? "yes" : "no"), in Applications: \(runsFromApplications ? "yes" : "no")")
        for (name, x) in [("Dashboard", Service.dashboard), ("Telegram bot", .telegram)] where x.installed {
            lines.append("\(name): \(x.state), Python: \(x.pythonWorks ? "ok" : "broken"), complaint: \(x.complaint?.rawValue ?? "none")")
        }
        if let o = portOwner(), !o.ours { lines.append("Port \(dashboardURL.port!) is used by \(o.name)") }
        if let s {
            lines.append("Missing permissions: \(s.missing.isEmpty ? "none" : s.missing.map(\.title).joined(separator: ", "))")
            lines.append("Dashboard: \(s.dashboard), answers: \(s.dashboardAnswering), shared: \(s.net.dashboardLink == nil ? "no" : "yes"), HTTPS: \(s.net.https), devices: \(s.net.phone ?? "none"), online: \(s.net.phoneOnline)")
            lines.append("Local network sharing: \(s.lan.on ? s.lan.works ? "on" : "on, paused " + s.lan.problem : "off")")
            if s.net.dashboardLink != nil { lines.append("Link test: \(s.net.testLink())") }
            lines.append("Ports shared: \(sharedPorts().sorted().map(String.init).joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }
}
