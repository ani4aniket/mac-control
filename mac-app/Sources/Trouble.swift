// Why a setup step failed, in words that say what to do. Installers print pages of text; people need one sentence.
import AppKit
import Foundation

enum Cause: String {
    case offline, certificate, full, brewBusy, folder, tools, licence, notAdmin, macOS, badToken, botElsewhere

    /// The cause hidden in what a command printed. The most exact ones first.
    static func of(_ out: String) -> Cause? {
        let o = out.lowercased()
        func has(_ words: String...) -> Bool { words.contains { o.contains($0) } }
        if has("xcode license", "license agreements", "xcodebuild -license") { return .licence }
        if has("invalid active developer path", "no developer tools were found", "xcrun: error", "command line tools are too outdated", "command line tools are not", "install the command line tools") { return .tools }
        if has("no space left", "not enough free space", "disk quota exceeded") { return .full }
        if has("another active homebrew", "has already locked", "process is already running") { return .brewBusy }
        if has("need to be an administrator", "not in the sudoers", "sudo access") { return .notAdmin }
        if has("unsupported macos", "do not provide support for this", "requires macos", "macos version is too old") { return .macOS }
        if has("terminated by other getupdates", "webhook is active") { return .botElsewhere }
        if has("invalidtoken", "the token `", "error_code\":401") { return .badToken }
        if has("certificate verify failed", "ssl certificate problem", "certificate has expired", "self-signed certificate", "self signed certificate") { return .certificate }
        if has("could not resolve", "couldn't resolve", "nodename nor servname", "name resolution", "failed to establish a new connection", "newconnectionerror", "network is unreachable", "internet connection appears", "failed to connect", "connection timed out", "read timed out", "operation timed out", "connection reset", "no matching distribution found") { return .offline }
        if has("permission denied", "not writable", "operation not permitted") { return .folder }
        return nil
    }
    var text: String {
        switch self {
        case .offline: return "The internet connection didn't work. Check it, turn off any VPN or blocker, then try again."
        case .certificate: return "The secure connection was refused. Check this Mac's date and time. A work network or security program can also cause this: try another network."
        case .full: return "This Mac's disk is full. Make some room, then try again."
        case .brewBusy: return "Homebrew is busy with something else. Wait until that is done, then try again."
        case .folder: return "macOS didn't let it write to a folder. Restart this Mac, then try again. If Homebrew was installed by another account, do this from that account."
        case .tools: return "Apple's command line tools are missing or damaged. This can happen after a macOS update. Install them again in the Setup guide."
        case .licence: return "Xcode's license hasn't been accepted yet. Open Xcode once, accept it, then try again."
        case .notAdmin: return "This needs an administrator account. Log in with one, or ask whoever manages this Mac."
        case .macOS: return "It doesn't support this version of macOS. Update macOS, then try again."
        case .badToken: return "Telegram no longer accepts the bot's token. Copy a new one from BotFather."
        case .botElsewhere: return "The same bot is used somewhere else, such as on another Mac. Turn it off there, or make a new bot."
        }
    }
}

/// "The tools couldn't be installed." with the reason, or where to find it. Keeps what was printed in a log.
func explain(_ what: String, _ out: String, log: String) -> String {
    writeLog(out, log)
    return what + " " + (Cause.of(out)?.text ?? "Try again. If it keeps happening, \(log) says why.")
}

let isAdmin: Bool = {
    var groups = [gid_t](repeating: 0, count: 64), n = Int32(64)
    let mine = getpwuid(uid).map { $0.pointee.pw_gid } ?? 20
    return groups.withUnsafeMutableBufferPointer { b in
        b.baseAddress!.withMemoryRebound(to: Int32.self, capacity: 64) { getgrouplist(NSUserName(), Int32(mine), $0, &n) }
    } >= 0 && groups.prefix(Int(max(0, n))).contains(80)
}()

/// Says so before a long download, not after it. `needed` in MB.
func noRoom(_ needed: Int) -> String? {
    let free = (try? URL(fileURLWithPath: home).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    return free / 1_000_000 < Int64(needed) ? "This needs \(needed >= 1000 ? "\(needed / 1000) GB" : "\(needed) MB") of free space, and this Mac has \(free / 1_000_000) MB. Make some room, then try again." : nil
}

/// Apple's command line tools: not only there, but working. A yes is kept for a while, because asking takes a moment.
enum AppleTools {
    private static let lock = NSLock()
    private static var worked = Date.distantPast
    static func trouble() -> (missing: Bool, cause: Cause?) {
        lock.lock(); defer { lock.unlock() }
        guard Date().timeIntervalSince(worked) > 300 else { return (false, nil) }
        let (rc, path) = sh("/usr/bin/xcode-select", ["-p"])
        guard rc == 0 else { return (true, nil) }
        guard FileManager.default.fileExists(atPath: path.trimmingCharacters(in: .whitespacesAndNewlines)) else { return (true, .tools) }
        let (ok, out) = sh("/usr/bin/python3", ["-c", "import venv"], timeout: 30)
        if ok == 0 { worked = Date(); return (false, nil) }
        return (true, Cause.of(out) ?? .tools)
    }
}

/// Homebrew, with the patience people don't have: it waits for another Homebrew, and tries again with a fresh list.
func brewInstall(_ names: [String], have: () -> Bool, log: String, what: String) -> String? {
    if have() { return nil }
    guard let brew = tool("brew") else { return "Install Homebrew first." }
    if let full = noRoom(1500) { return full }
    let env = ["NONINTERACTIVE": "1", "HOMEBREW_NO_ENV_HINTS": "1"]
    var out = ""
    for attempt in 0..<4 {
        out = sh(brew, ["install"] + names, env: env, timeout: 1800).1
        if have() { return nil }
        switch Cause.of(out) {
        case .brewBusy: Thread.sleep(forTimeInterval: pause)
        case .offline, .full, .licence, .tools, .notAdmin: return explain(what, out, log: log)
        default: if attempt > 0 { return explain(what, out, log: log) }; sh(brew, ["update"], env: env, timeout: 600)
        }
    }
    return explain(what, out, log: log)
}
#if PREVIEW
private let pause = 0.2
#else
private let pause = 20.0
#endif

// ------------------------------------------------------------------ the two services
extension Service {
    var folder: String { label.hasSuffix("mac-control") ? "\(home)/.mac-control" : "\(home)/.tg-agent" }
    private var isDashboard: Bool { label.hasSuffix("mac-control") }

    /// Its Python still works. A macOS, Homebrew or Python update can take it away.
    var pythonWorks: Bool {
        sh(folder + "/venv/bin/python", ["-c", isDashboard ? "import flask" : "import telegram, dotenv, PIL"], timeout: 40).0 == 0
    }
    /// Installs its files again. Settings stay as they are.
    func reinstall() -> String? {
        let (rc, out) = sh("/bin/zsh", [servicesFolder + (isDashboard ? "/mac-control" : "/telegram-agent") + "/install.sh"], timeout: 1800)
        return rc == 0 ? nil : explain(isDashboard ? "The dashboard couldn't be set up." : "The bot couldn't be set up.", out, log: isDashboard ? "setup.log" : "telegram-setup.log")
    }
    /// Whether it says this again from now on.
    func complains(of cause: Cause, within seconds: Int) -> Bool {
        let path = folder + "/logs/out.log"
        guard let f = FileHandle(forReadingAtPath: path), (try? f.seekToEnd()) != nil else { return false }
        for _ in 0..<seconds {
            sleep(1)
            if Cause.of(String(decoding: f.readDataToEndOfFile(), as: UTF8.self)) == cause { return true }
        }
        return false
    }
    /// What it complained about lately.
    var complaint: Cause? {
        for name in ["err.log", "out.log"] {
            let path = folder + "/logs/" + name
            guard let at = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date, Date().timeIntervalSince(at) < 180,
                  let f = FileHandle(forReadingAtPath: path), let end = try? f.seekToEnd() else { continue }
            try? f.seek(toOffset: end > 4000 ? end - 4000 : 0)
            if let c = Cause.of(String(decoding: (try? f.readToEnd()) ?? Data(), as: UTF8.self)) { return c }
        }
        return nil
    }
}

/// Another program on the dashboard's port, or an old copy of the dashboard that was left behind.
func portOwner() -> (pid: Int32, name: String, ours: Bool)? {
    let out = sh("/usr/sbin/lsof", ["-nP", "-iTCP:\(dashboardURL.port!)", "-sTCP:LISTEN", "-Fpc"]).1.split(separator: "\n")
    guard let pid = out.first(where: { $0.hasPrefix("p") }).flatMap({ Int32($0.dropFirst()) }) else { return nil }
    let args = sh("/bin/ps", ["-o", "args=", "-p", String(pid)]).1
    let name = out.first { $0.hasPrefix("c") }.map { String($0.dropFirst()) } ?? "Another program"
    return (pid, name, args.contains("\(home)/.mac-control/app/mac-control/app.py"))
}

/// Gets the dashboard to answer. Returns what is left for a person.
func repairDashboard(say: (String) -> Void) -> Need? {
    func answers(_ seconds: Int) -> Bool { for _ in 0..<seconds * 2 { if dashboardAnswers() { return true }; usleep(500_000) }; return dashboardAnswers() }
    let s = Service.dashboard
    if dashboardAnswers() { return nil }
    say("Starting the dashboard…")
    s.stop()
    if let o = portOwner() {
        guard o.ours else { return Need(title: "Another program is in the way", detail: "\(o.name) uses the port that the dashboard needs (\(dashboardURL.port!)). Quit it, then try again.", button: "Try again") }
        kill(o.pid, SIGTERM); usleep(1_500_000)
    }
    var fresh = false
    if !s.pythonWorks {
        say("Repairing the dashboard…")
        if let failure = s.reinstall() { return Need(title: "The dashboard needs a repair", detail: failure, button: "Try again") }
        fresh = true
    } else { _ = s.start() }
    if answers(10) { return nil }
    if !fresh {
        say("Repairing the dashboard…")
        if let failure = s.reinstall() { return Need(title: "The dashboard needs a repair", detail: failure, button: "Try again") }
        if answers(15) { return nil }
    }
    if !s.loaded { return Need(title: "macOS blocks the dashboard", detail: "In the window that opens, find Mac Ctrl under Allow in the Background (or App Background Activity) and switch it on. Then check again.", button: "Open Login Items", fix: .loginItems) }
    return Need(title: "The dashboard doesn't start", detail: s.complaint?.text ?? "Restart this Mac and try again. If that doesn't help, its log says why.", button: "Show log", fix: .showLog)
}

/// The same for the Telegram bot, if it is set up and switched on.
func repairBot(say: (String) -> Void) -> Need? {
    let s = Service.telegram
    guard s.installed, s.loaded else { return nil }
    if !s.running || !s.pythonWorks {
        say("Repairing the Telegram bot…")
        if s.complaint == .badToken { return bot(.badToken) }
        if let failure = s.reinstall() { return Need(title: "The Telegram bot needs a repair", detail: failure, button: "Try again") }
        usleep(4_000_000)
    }
    // Two of them can meet for a moment when one restarts, so look whether it goes on
    if s.running, s.complaint == .botElsewhere { say("Watching the Telegram bot…"); if s.complains(of: .botElsewhere, within: 40) { return bot(.botElsewhere) } }
    if !s.running, s.complaint == .badToken { return bot(.badToken) }
    return s.running ? nil : Need(title: "The Telegram bot doesn't start", detail: s.complaint?.text ?? "Connect it again with its token from BotFather.", button: "Connect it again", fix: .newBot)
    func bot(_ c: Cause) -> Need { Need(title: c == .badToken ? "The bot's token doesn't work" : "Your bot is used somewhere else", detail: c.text, button: "Connect it again", fix: .newBot) }
}

/// Apple's tools first, because the rest needs them.
/// `onlyOn` leaves alone what the person switched off.
func repairServices(onlyOn: Bool = false, say: (String) -> Void) -> Need? {
    guard var n = findTrouble(onlyOn, say) else { return nil }
    n.services = true
    return n
}
private func findTrouble(_ onlyOn: Bool, _ say: (String) -> Void) -> Need? {
    guard Service.dashboard.installed else { return nil }
    if onlyOn && !Service.dashboard.loaded { return repairBot(say: say) }
    if !Service.dashboard.running || !dashboardAnswers() || !Service.dashboard.pythonWorks {
        let t = AppleTools.trouble()
        if t.missing { return Need(title: t.cause == .licence ? "Accept Xcode's license" : "Install Apple's command line tools", detail: (t.cause ?? .tools).text, button: t.cause == .licence ? "Open Xcode" : "Install tools", fix: .installTools) }
        if let n = repairDashboard(say: say) { return n }
    }
    return repairBot(say: say)
}
