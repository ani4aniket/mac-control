// Everything that talks to macOS: launchd services, Tailscale, permissions.
import AppKit
import ApplicationServices
import Foundation

let logsFolder = "\(home)/.mac-control/logs"
#if PREVIEW
let dashboardURL = URL(string: "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["MC_DASHBOARD"] ?? "8787"))!
#else
let dashboardURL = URL(string: "http://127.0.0.1:8787")!
#endif
let runsFromApplications = Bundle.main.bundlePath.hasPrefix("/Applications/")

/// Runs a command and returns its exit code and output. Stops it after `timeout` seconds.
@discardableResult
func sh(_ path: String, _ args: [String], env extra: [String: String] = [:], timeout: Double = 15) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    if runsFromApplications { env["MC_APP"] = Bundle.main.bundlePath }  // the installers make the services run through it
    env.merge(extra) { $1 }
    p.environment = env
    p.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (127, error.localizedDescription) }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    killer.cancel()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Runs a fresh copy of this app that answers for itself. An ordinary child gets the permissions of the running app, and
/// macOS may keep those as they were until the app quits, so a switch that was just turned on would look off.
func freshCopy(_ args: [String], timeout: Double = 15) -> (Int32, String) {
    typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return sh(appBinary, args, timeout: timeout) }
    var attr: posix_spawnattr_t?, files: posix_spawn_file_actions_t?, ends: [Int32] = [0, 0], pid: pid_t = 0
    guard pipe(&ends) == 0 else { return sh(appBinary, args, timeout: timeout) }
    posix_spawnattr_init(&attr); posix_spawn_file_actions_init(&files)
    defer { posix_spawnattr_destroy(&attr); posix_spawn_file_actions_destroy(&files) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
    _ = unsafeBitCast(found, to: Disclaim.self)(&attr, 1)
    posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&files, ends[1], 1)
    posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0)
    var argv: [UnsafeMutablePointer<CChar>?] = ([appBinary] + args).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    let rc = posix_spawn(&pid, appBinary, &files, &attr, &argv, environ)
    close(ends[1])
    let out = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true)
    guard rc == 0 else { return (127, String(cString: strerror(rc))) }
    let child = pid
    let killer = DispatchWorkItem { kill(child, SIGTERM) }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = out.readDataToEndOfFile()
    killer.cancel()
    var status: Int32 = 0
    while waitpid(child, &status, 0) == -1 && errno == EINTR {}
    return (status == 0 ? 0 : 1, String(decoding: data, as: UTF8.self))
}

/// Whether the dashboard really answers, not only whether its program is running.
func dashboardAnswers() -> Bool {
    // its own words, because another program on this port would answer too
    sh("/usr/bin/curl", ["-s", "-m", "4", dashboardURL.absoluteString + "/api/health"]).1.filter { !$0.isWhitespace }.hasPrefix("{\"ok\":true")
}

// ------------------------------------------------------------------ services
enum ServiceState { case off, waiting, on }

struct Service {
    let label: String
    let logs: String
    #if PREVIEW
    private static let base = ProcessInfo.processInfo.environment["MC_LABEL"] ?? "com.local"  // tests use names of their own
    #else
    private static let base = "com.local"
    #endif
    static let dashboard = Service(label: base + ".mac-control", logs: logsFolder)
    static let telegram = Service(label: base + ".tg-agent", logs: "\(home)/.tg-agent/logs")
    static let keepAwake = Service(label: base + ".keep-awake", logs: logsFolder)
    static let keepDisplay = Service(label: base + ".keep-display", logs: logsFolder)  // switched in the dashboard

    var plist: String { "\(home)/Library/LaunchAgents/\(label).plist" }
    var target: String { "gui/\(uid)/\(label)" }
    var installed: Bool { FileManager.default.fileExists(atPath: plist) }
    var loaded: Bool { sh("/bin/launchctl", ["print", target]).0 == 0 }
    var pid: Int32? {
        let (rc, out) = sh("/bin/launchctl", ["print", target])
        guard rc == 0 else { return nil }
        let line = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("pid = ") }
        return line.flatMap { Int32($0.dropFirst(6)) }
    }
    var running: Bool { pid != nil }
    /// `waiting`: switched on, but not running this moment. macOS starts it again within seconds.
    var state: ServiceState { running ? .on : loaded ? .waiting : .off }
    var startedAt: Date? {
        guard let pid else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
    }

    /// Rewrites the service's settings with `change`. Returns true if that made a difference.
    private func edit(_ change: (inout [String: Any]) -> Void) -> Bool {
        guard let data = FileManager.default.contents(atPath: plist),
              let old = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return false }
        var new = old
        change(&new)
        guard !NSDictionary(dictionary: old).isEqual(to: new),
              let out = try? PropertyListSerialization.data(fromPropertyList: new, format: .xml, options: 0) else { return false }
        return (try? out.write(to: URL(fileURLWithPath: plist), options: .atomic)) != nil
    }

    /// Start at login, and again if it stops. Older versions had to be started by hand: one that is off now is
    /// marked to stay off, so this never turns on something the person had turned off.
    @discardableResult
    func comeBackByItself() -> Bool {
        guard runsFromApplications, installed else { return false }
        let changed = edit { $0["RunAtLoad"] = true; $0["KeepAlive"] = true }
        if changed && !loaded { sh("/bin/launchctl", ["disable", target]) }
        return changed
    }

    /// Make the service run through this app, so it gets the app's permissions. Returns true if changed.
    @discardableResult
    func routeThroughApp() -> Bool {
        // A copy opened from a disk image or a build folder must never take over the services.
        guard runsFromApplications, label != Service.keepAwake.label else { return false }
        return edit { dict in
            guard var args = dict["ProgramArguments"] as? [String], !args.isEmpty else { return }
            if args.count >= 2, args[1] == "--run" { args.removeFirst(2) }  // the app may have moved
            dict["ProgramArguments"] = [appBinary, "--run"] + args
        }
    }

    /// Starts the service and reports whether it is still running a moment later.
    func start() -> Bool {
        if running { return true }
        if label == Service.keepAwake.label && !installed { writeKeepAwakePlist() }
        guard installed else { return false }
        let rerouted = routeThroughApp(), updated = comeBackByItself()
        if (rerouted || updated) && loaded { stop() }
        sh("/bin/launchctl", ["enable", target])
        if !loaded { sh("/bin/launchctl", ["bootstrap", "gui/\(uid)", plist]) }
        sh("/bin/launchctl", ["kickstart", target])
        usleep(1_500_000)
        if label == Service.dashboard.label { for _ in 0..<20 where !dashboardAnswers() { usleep(500_000) } }
        return running
    }

    /// `stayOff` also keeps it off at the next login, for when the person switches it off.
    func stop(stayOff: Bool = false) {
        if loaded {
            sh("/bin/launchctl", ["bootout", target])
            for _ in 0..<40 where loaded { usleep(250_000) }
        }
        if stayOff { sh("/bin/launchctl", ["disable", target]) }
    }

    /// Same job the dashboard writes, so either one can switch it.
    private func writeKeepAwakePlist() {
        let dict: [String: Any] = ["Label": label, "ProgramArguments": ["/usr/bin/caffeinate", "-i", "-s", "-m"],
                                   "RunAtLoad": true, "KeepAlive": true]
        try? FileManager.default.createDirectory(atPath: "\(home)/Library/LaunchAgents", withIntermediateDirectories: true)
        if let d = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) {
            try? d.write(to: URL(fileURLWithPath: plist), options: .atomic)
        }
    }
}

/// True when macOS itself is set never to sleep on mains power.
func macNeverSleeps() -> Bool {
    let out = sh("/usr/bin/pmset", ["-g", "custom"]).1
    guard let ac = out.range(of: "AC Power:") else { return false }
    for line in out[ac.upperBound...].split(separator: "\n") {
        let words = line.split(separator: " ")
        if words.first == "sleep", words.count > 1 { return words[1] == "0" }
    }
    return false
}

// ------------------------------------------------------------------ Tailscale
struct SharedApp: Equatable, Identifiable {
    var port: Int
    var url: String
    var running: Bool
    var name = ""    // its project's folder, if known
    var title: String { name.isEmpty ? "Port \(port)" : name }
    var id: Int { port }
}

struct Tailnet: Equatable {
    enum State { case missing, off, signedOut, unapproved, otherUser, starting, silent, on }
    var state = State.missing
    var host = ""
    var ip = ""
    var https = true            // the account may have certificates, which links need
    var phone: String?          // "iPhone", "Phone", or "Your device" for another computer
    var phoneOnline = true
    var dashboardLink: String?  // set once the dashboard is shared
    var openOn: String?         // the device that has the dashboard open now, named like `phone`
    var phoneSignedIn = false   // a phone has used the dashboard since it started
    var apps: [SharedApp] = []

    /// Tailscale's own app, wherever it is. The App Store and the website have different ones.
    static var app: URL? {
        ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"].lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }
    /// Every Tailscale on this Mac. There can be two, such as the app and Homebrew's, and only one of them runs.
    static var all: [String] {
        #if PREVIEW
        if let test = ProcessInfo.processInfo.environment["MC_TAILSCALE"] { return test.split(separator: ":").map(String.init) }
        #endif
        let bundled = "/Contents/MacOS/Tailscale"
        var found: [String] = []
        for p in ["/Applications/Tailscale.app" + bundled, app.map { $0.path + bundled } ?? "", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale", "/opt/local/bin/tailscale"] + running()
        where !found.contains(p) && FileManager.default.isExecutableFile(atPath: p) { found.append(p) }
        return found
    }
    /// The command next to any Tailscale that runs now, however it was installed.
    private static func running() -> [String] {
        sh("/bin/ps", ["-axo", "comm="]).1.split(separator: "\n").compactMap { line in
            let path = String(line), name = (path as NSString).lastPathComponent.lowercased()
            guard path.hasPrefix("/"), name == "tailscaled" || path.hasSuffix("Tailscale.app" + "/Contents/MacOS/Tailscale") else { return nil }
            return name == "tailscaled" ? (path as NSString).deletingLastPathComponent + "/tailscale" : path
        }
    }
    private static let lock = NSLock()
    private static var answering: String?   // the one that answered last
    static var cli: String? {
        get { lock.lock(); defer { lock.unlock() }; return answering ?? all.first }
        set { lock.lock(); answering = newValue; lock.unlock() }
    }
    static func run(_ args: [String], timeout: Double = 15) -> (Int32, String) {
        guard let cli else { return (127, "Tailscale isn't installed.") }
        return run(cli, args, timeout)
    }
    // The app's own binary only acts as a command line tool when it is told to.
    static func run(_ cli: String, _ args: [String], _ timeout: Double) -> (Int32, String) {
        sh(cli, args, env: ["TAILSCALE_BE_CLI": "1", "SHLVL": "1"], timeout: timeout)
    }
    /// It may print warnings before or after the answer.
    static func json(_ out: String) -> [String: Any] {
        guard let a = out.firstIndex(of: "{"), let b = out.lastIndex(of: "}"), a < b else { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(out[a...b].utf8)) as? [String: Any]) ?? [:]
    }

    private static func state(_ s: [String: Any]) -> State {
        switch s["BackendState"] as? String {
        case "Running": return .on
        case "Stopped": return .off
        case "NeedsLogin": return .signedOut
        case "NeedsMachineAuth": return .unapproved
        case "InUseOtherUser": return .otherUser
        case "Starting": return .starting
        default: return .silent
        }
    }

    /// For the Tailscale row: "Connected", "Signed out".
    var status: String {
        switch state {
        case .on: return "Connected"
        case .missing: return "Not installed"
        case .off: return "Off"
        case .signedOut: return "Signed out"
        case .unapproved: return "Waiting for approval"
        case .otherUser: return "Used by another account"
        case .starting: return "Starting"
        case .silent: return "Doesn't answer"
        }
    }

    /// What is wrong, and what to do about it.
    var trouble: (String, String) {
        switch state {
        case .signedOut: return ("Tailscale is signed out", "Open it and sign in with the same account as on your phone.")
        case .unapproved: return ("Tailscale waits for approval", "Whoever manages the Tailscale account has to approve this Mac, on Tailscale's website.")
        case .otherUser: return ("Tailscale is used by another account", "Someone else who is logged in to this Mac uses it. Quit it there, then open it here.")
        case .starting: return ("Tailscale is starting", "This takes a moment. If it stays here, turn Tailscale off and on again in its menu.")
        case .silent: return ("Tailscale doesn't answer", "It may be open but not finished setting up. Open it and allow what it asks for, or quit it and open it again.")
        default: return ("Tailscale is off", "Mac Ctrl can connect it for you.")
        }
    }

    /// The folder name of the project whose server listens on this port, such as "web-frontend".
    private static func projectName(_ port: Int) -> String {
        let out = sh("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-a", "-u", String(uid), "-Fp"]).1
        let pids = out.split(separator: "\n").filter { $0.hasPrefix("p") }.map { String($0.dropFirst()) }
        // Tailscale's own helper listens on the ports it shares too, under another name, so go by its full path.
        let pid = pids.first { p in
            var path = [CChar](repeating: 0, count: 4096)
            return proc_pidpath(Int32(p) ?? 0, &path, 4096) > 0 && !String(cString: path).lowercased().contains("tailscale")
        }
        guard let pid else { return "" }
        let at = sh("/usr/sbin/lsof", ["-a", "-p", pid, "-d", "cwd", "-Fn"]).1
        let folder = at.split(separator: "\n").first { $0.hasPrefix("n/") }.map { String($0.dropFirst()) } ?? ""
        return folder.isEmpty || folder == "/" || folder == home ? "" : (folder as NSString).lastPathComponent
    }

    static func sharedPorts() -> Set<Int> {
        Set((json(run(["serve", "status", "--json"]).1)["Web"] as? [String: Any] ?? [:]).keys.compactMap { $0.split(separator: ":").last.flatMap { Int($0) } })
    }

    static func read() -> Tailnet {
        var t = Tailnet()
        var s: [String: Any] = [:], used: String?
        for c in all {  // the one that runs, or else the first that says anything
            let answer = json(run(c, ["status", "--json"], 8).1), now = state(answer)
            if t.state == .missing || t.state == .silent && now != .silent || now == .on { (t.state, s, used) = (now, answer, c) }
            if now == .on { break }
        }
        cli = used
        guard t.state == .on else { return t }
        t.host = ((s["Self"] as? [String: Any])?["DNSName"] as? String ?? "").trimmingCharacters(in: ["."])
        t.ip = (s["TailscaleIPs"] as? [String])?.first { $0.contains(".") } ?? ""
        t.https = !((s["CertDomains"] as? [String]) ?? []).isEmpty
        let peers = ((s["Peer"] as? [String: [String: Any]]) ?? [:]).values
        let phones = peers.filter { ["iOS", "android"].contains($0["OS"] as? String) }
        let known = phones.isEmpty ? Array(peers) : phones
        let online = known.filter { $0["Online"] as? Bool == true }
        let kind = (online.first ?? known.first)?["OS"] as? String
        t.phone = kind.map { $0 == "iOS" ? "iPhone" : $0 == "android" ? "Phone" : "Your device" }
        t.phoneOnline = !online.isEmpty
        // Who used the dashboard by its Tailscale link. An open page asks for something at least every 15 seconds.
        let visits = json(sh("/usr/bin/curl", ["-s", "-m", "4", dashboardURL.absoluteString + "/api/visits"]).1)["visits"] as? [[String: Any]] ?? []
        for v in visits {
            guard let ip = v["ip"] as? String, let ago = v["ago"] as? Int, let os = peers.first(where: { ($0["TailscaleIPs"] as? [String])?.contains(ip) == true })?["OS"] as? String else { continue }
            let kind = os == "iOS" ? "iPhone" : os == "android" ? "Phone" : "Your device"
            if ago <= 40 && (t.openOn == nil || kind != "Your device") { t.openOn = kind }
            if kind != "Your device" && v["signed_in"] as? Bool == true { t.phoneSignedIn = true }
        }
        let web = json(run(["serve", "status", "--json"]).1)["Web"] as? [String: [String: Any]] ?? [:]
        for (address, site) in web {
            guard let handlers = site["Handlers"] as? [String: [String: Any]],
                  let proxy = handlers["/"]?["Proxy"] as? String,
                  let target = URLComponents(string: proxy)?.port,
                  let port = address.split(separator: ":").last.flatMap({ Int($0) }) else { continue }
            let link = "https://" + (port == 443 ? String(address.dropLast(4)) : address)
            if target == dashboardURL.port { t.dashboardLink = link; continue }
            let up = sh("/usr/bin/nc", ["-z", "-G", "1", "localhost", String(target)], timeout: 3).0 == 0
            t.apps.append(SharedApp(port: port, url: link, running: up, name: up ? projectName(target) : ""))
        }
        t.apps.sort { $0.port < $1.port }
        return t
    }
}

// ------------------------------------------------------------------ permissions
enum Permission: String, CaseIterable, Identifiable {
    case screen, accessibility, disk
    var id: String { rawValue }
    var title: String {
        switch self {
        case .screen: return "Screen Recording"
        case .accessibility: return "Accessibility"
        case .disk: return "Full Disk Access"
        }
    }
    var use: String {
        switch self {
        case .screen: return "For seeing the screen"
        case .accessibility: return "For remote clicks and typing. You can choose which apps"
        case .disk: return "For opening your folders. You can choose which"
        }
    }

    /// What doesn't work without these, to follow "You can connect, but".
    static func lost(_ missing: [Permission]) -> String {
        let see = missing.contains(.screen), click = missing.contains(.accessibility)
        return see && click ? "not see or control the screen" : see ? "not see the screen" : click ? "not click or type" : "some folders won't open"
    }

    /// When Allow… was last pressed, kept in settings because macOS may quit this app when the switch is turned on.
    private static let askedKey = "askedAt", guideKey = "askedInGuide"
    static func remember(inGuide: Bool) { UserDefaults.standard.set(Date(), forKey: askedKey); UserDefaults.standard.set(inGuide, forKey: guideKey) }
    static func forgetAsking() { UserDefaults.standard.removeObject(forKey: askedKey) }
    static var asking: Bool { (UserDefaults.standard.object(forKey: askedKey) as? Date).map { abs($0.timeIntervalSinceNow) < 600 } ?? false }
    static var askedInGuide: Bool { UserDefaults.standard.bool(forKey: guideKey) }

    /// Asked through a fresh copy of this app, see freshCopy.
    static func missing() -> [Permission] { read().missing }
    static func read(_ answer: String = freshCopy(["--perms"]).1) -> (missing: [Permission], apps: [String]) {
        guard let d = answer.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            return ((UserDefaults.standard.stringArray(forKey: "missing") ?? []).compactMap(Permission.init), [])  // no answer: what was true last time
        }
        let folders = j["folders"] as? [String] ?? []
        return (allCases.filter { j[$0.rawValue] as? Bool == false && !($0 == .disk && !folders.isEmpty) }, j["apps"] as? [String] ?? [])
    }

    /// What worked when this was last looked at. Nothing if it never was.
    static var worked: [Permission] {
        UserDefaults.standard.stringArray(forKey: "missing").map { m in allCases.filter { !m.contains($0.rawValue) } } ?? []
    }

    /// True if a permission was allowed after a running service started: it can't use it until it restarts.
    /// Remembered in settings, because macOS may quit and reopen this app when one is allowed.
    static func restartNeeded(missing: [Permission]) -> Bool {
        let d = UserDefaults.standard, now = missing.map(\.rawValue)
        let before = d.stringArray(forKey: "missing") ?? now
        if before.contains(where: { !now.contains($0) }) { d.set(Date(), forKey: "allowedAt") }
        d.set(now, forKey: "missing")
        guard let allowed = d.object(forKey: "allowedAt") as? Date else { return false }
        return [Service.dashboard, .telegram].contains { $0.startedAt.map { $0 < allowed } ?? false }
    }

    private var settings: URL {
        let pane = ["screen": "Privacy_ScreenCapture", "accessibility": "Privacy_Accessibility", "disk": "Privacy_AllFiles"][rawValue]!
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane)!
    }
    func openSettings() { NSWorkspace.shared.open(settings) }

    func request() {
        switch self {
        case .screen: if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(settings) }
        case .accessibility:
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(opts) { NSWorkspace.shared.open(settings) }
        case .disk:  // macOS has no prompt for this one: open the pane and show the app, ready to drag in
            NSWorkspace.shared.open(settings)
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
    }
}
