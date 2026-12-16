// Everything that talks to macOS: launchd services, Tailscale, permissions.
import AppKit
import ApplicationServices
import Foundation

let logsFolder = "\(home)/.mac-control/logs"
let dashboardURL = URL(string: "http://127.0.0.1:8787")!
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

/// Whether the dashboard really answers, not only whether its program is running.
func dashboardAnswers() -> Bool {
    let code = sh("/usr/bin/curl", ["-s", "-o", "/dev/null", "-m", "4", "-w", "%{http_code}", dashboardURL.absoluteString + "/api/health"]).1
    return (Int(code) ?? 0) > 0 && (Int(code) ?? 0) < 500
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
    enum State { case missing, off, on }
    var state = State.missing
    var host = ""
    var phone: String?          // "iPhone", "Phone", or "Your device" for another computer
    var phoneOnline = true
    var dashboardLink: String?  // set once the dashboard is shared
    var apps: [SharedApp] = []

    static var cli: String? {
        ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    // The app's own binary only acts as a command line tool when it looks like it came from a shell.
    static func run(_ args: [String], timeout: Double = 15) -> (Int32, String) {
        guard let cli else { return (127, "Tailscale isn't installed.") }
        return sh(cli, args, env: ["SHLVL": "1"], timeout: timeout)
    }
    private static func json(_ args: [String]) -> [String: Any] {
        let out = run(args).1
        guard let start = out.firstIndex(of: "{"), let d = String(out[start...]).data(using: .utf8) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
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

    static func read() -> Tailnet {
        var t = Tailnet()
        guard cli != nil else { return t }
        let s = json(["status", "--json"])
        guard s["BackendState"] as? String == "Running" else { t.state = .off; return t }
        t.state = .on
        t.host = ((s["Self"] as? [String: Any])?["DNSName"] as? String ?? "").trimmingCharacters(in: ["."])
        let peers = ((s["Peer"] as? [String: [String: Any]]) ?? [:]).values
        let phones = peers.filter { ["iOS", "android"].contains($0["OS"] as? String) }
        let known = phones.isEmpty ? Array(peers) : phones
        let online = known.filter { $0["Online"] as? Bool == true }
        let kind = (online.first ?? known.first)?["OS"] as? String
        t.phone = kind.map { $0 == "iOS" ? "iPhone" : $0 == "android" ? "Phone" : "Your device" }
        t.phoneOnline = !online.isEmpty
        let web = json(["serve", "status", "--json"])["Web"] as? [String: [String: Any]] ?? [:]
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

    /// Asked through a fresh copy of this app, because macOS caches the answers inside a running one.
    static func missing() -> [Permission] { read().missing }
    static func read() -> (missing: [Permission], apps: [String]) {
        let out = sh(appBinary, ["--perms"]).1
        guard let d = out.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return ([], []) }
        let folders = j["folders"] as? [String] ?? []
        return (allCases.filter { j[$0.rawValue] as? Bool == false && !($0 == .disk && !folders.isEmpty) }, j["apps"] as? [String] ?? [])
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
