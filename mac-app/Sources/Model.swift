// What the panel shows, and what its controls do.
import AppKit
import CryptoKit
import ServiceManagement
import SwiftUI

/// One reading of the Mac. Plain data, so every state can be previewed and checked.
struct Snapshot: Equatable {
    var inApplications = true
    var hasTools = true
    var toolsCause: Cause?       // why they don't work, when they are there
    var dashboardInstalled = true
    var dashboard = ServiceState.on
    var dashboardAnswering = true
    var telegramInstalled = true
    var telegram = ServiceState.on
    var keepAwake = ServiceState.on
    var neverSleeps = false
    var net = Tailnet()
    var lan = Lan()
    var missing: [Permission] = []
    var apps: [String] = []     // chosen instead of control over every app
    var folders: [String] = []  // chosen instead of Full Disk Access
    var hasBrew = true, hasTmux = true, hasCliclick = true, hasClaude = true, claudeSignedIn = true
    var hasVoice = true         // Whisper and its speech model
    var claudeToken = false     // the bot has a one-year token, so it doesn't need the normal sign-in
    var ai = AI.claude, aiFilledIn = true   // who does what is asked in plain words
    var aiOpen: Bool { ai == .claude && !hasClaude && !claudeToken }   // none was set up yet, so none is suggested
    var aiReady: Bool { ai == .claude ? hasClaude && (claudeSignedIn || claudeToken) : aiFilledIn }
    var restartNeeded = false   // a permission was allowed after the services started
    var dashboardOn: Bool { dashboard == .on }
    var telegramOn: Bool { telegram == .on }
    var keepAwakeOn: Bool { keepAwake != .off }

    static func read() -> Snapshot {
        #if PREVIEW
        let placed = true
        #else
        let placed = runsFromApplications
        #endif
        let tools = AppleTools.trouble()
        let permissions = Permission.read(), missing = permissions.missing, dashboard = Service.dashboard.state
        return Snapshot(inApplications: placed,
                 hasTools: !tools.missing, toolsCause: tools.cause,
                 dashboardInstalled: Service.dashboard.installed, dashboard: dashboard,
                 dashboardAnswering: dashboard == .on && dashboardAnswers(),
                 telegramInstalled: Service.telegram.installed, telegram: Service.telegram.state,
                 keepAwake: Service.keepAwake.state, neverSleeps: macNeverSleeps(),
                 net: .read(), lan: dashboard == .on ? .read() : Lan(), missing: missing, apps: permissions.apps, folders: Folders.saved,
                 hasBrew: tool("brew") != nil, hasTmux: tool("tmux") != nil, hasCliclick: tool("cliclick") != nil,
                 hasClaude: tool("claude") != nil, claudeSignedIn: ClaudeSignIn.read(), hasVoice: Voice.ready, claudeToken: BotSettings.has("CLAUDE_CODE_OAUTH_TOKEN"),
                 ai: AI.chosen, aiFilledIn: AI.chosen.filledIn,
                 restartNeeded: Permission.restartNeeded(missing: missing))
    }
    var reach: Reach { Reach(self) }
}

enum Fix { case moveApp, installTools, setUp, getTailscale, openTailscale, startDashboard, restart, showLog, repair, share, addPhone, keepAwake, homeWifi, addTools, restartTailscale, loginItems, newBot }

/// Whether the Mac can be reached from away and, if not, the first thing to repair.
struct Reach: Equatable {
    var ok = true
    var symbol = "iphone.radiowaves.left.and.right"
    var title = ""
    var detail = ""
    var button = "Open dashboard"
    var fix: Fix?    // what the button repairs. Without one, it opens the dashboard.
    var unreachable = false   // it was set up, but neither the dashboard nor the bot can be used from away now
    var color: Color { ok ? .live : unreachable ? .alarm : .amber }

    init(_ s: Snapshot) {
        func stop(_ symbol: String, _ title: String, _ detail: String, _ button: String, _ fix: Fix) {
            (ok, self.symbol, self.title, self.detail, self.button, self.fix) = (false, symbol, title, detail, button, fix)
        }
        let telegram = s.telegramOn ? " Telegram still works." : "", home = s.lan.works   // reachable on the home network, so Tailscale may be missing
        if !s.inApplications {
            stop("arrow.down.app", "Move Mac Ctrl to Applications", "It has to run from there. The app can do this for you.", "Move it", .moveApp)
        } else if !s.dashboardInstalled && !s.hasTools {
            stop("hammer.fill", s.toolsCause == .licence ? "Accept Xcode's license" : "Install Apple's command line tools", s.toolsCause?.text ?? "Mac Ctrl needs them to run. It's a free download from Apple.", s.toolsCause == .licence ? "Open Xcode" : "Install tools", .installTools)
        } else if !s.dashboardInstalled {
            stop("sparkles", "Set up this Mac", "Installs the dashboard you'll use from your phone. Takes about a minute.", "Set up", .setUp)
        } else if s.lan.on && !home && s.net.state == .missing && s.dashboardAnswering {
            stop("wifi.slash", "Local network sharing is paused", "This isn't the network where you turned it on." + telegram, "Use it on this Wi-Fi…", .homeWifi)
        } else if s.net.state == .missing && !home {
            stop("network", "Install Tailscale", "It connects your phone to this Mac privately.", "Install Tailscale", .getTailscale)
        } else if s.net.state != .on && !home {
            let (title, why) = s.net.trouble
            stop("network.slash", title, why + telegram, "Fix it", .repair)
        } else if s.dashboard == .off {
            stop("power", "The dashboard is off", "There's nothing for your phone to open." + telegram, "Start dashboard", .startDashboard)
        } else if s.dashboard == .waiting {
            stop("arrow.clockwise", "The dashboard stopped", "It's starting again by itself. If this stays here, let Mac Ctrl repair it.", "Fix it", .repair)
        } else if !s.dashboardAnswering {
            stop("exclamationmark.triangle.fill", "The dashboard isn't responding", "It's running, but doesn't answer." + telegram, "Fix it", .repair)
        } else if s.net.dashboardLink == nil && !home {
            stop("link", "The dashboard isn't shared yet", "Only your own Tailscale devices will be able to open it.", "Share with my devices", .share)
        } else if !s.net.https && !home {
            stop("lock", "The link needs HTTPS", "Your Tailscale account has to turn it on once." + telegram, "Fix it", .repair)
        } else if s.net.phone == nil && !home {
            stop("iphone.gen3", "Add your phone to Tailscale", "Install Tailscale on it and sign in with the same account.", "Show me how", .addPhone)
        } else if !s.keepAwakeOn && !s.neverSleeps {
            stop("moon.zzz.fill", "This Mac may go to sleep", "You can reach it now, but not once it sleeps.", "Keep it awake", .keepAwake)
        } else if !s.missing.isEmpty {
            ok = false
            symbol = "hand.raised.fill"
            title = s.missing.count == 1 ? "Allow \(s.missing[0].title)" : "Allow \(s.missing.count) permissions"
            detail = "You can connect, but \(Permission.lost(s.missing))."
        } else if s.restartNeeded {
            stop("arrow.clockwise", "Restart to finish", "Your new permissions start working after a restart of the services.", "Restart services", .restart)
        } else if !s.hasTmux || !s.hasCliclick {
            stop("wrench.and.screwdriver.fill", "Add the last tools", "You can connect, but not \(s.hasTmux ? "click or type" : s.hasCliclick ? "use the terminal" : "click, type or use the terminal").", "Show me how", .addTools)
        } else {
            let phone = s.net.phone == "iPhone" ? "iPhone" : s.net.phone == "Phone" ? "phone" : "devices"
            if let open = s.net.openOn ?? s.lan.openOn {
                title = "Your \(open == "iPhone" ? "iPhone" : open == "Phone" ? "phone" : "other device") is connected"
                detail = "It has the dashboard open."
            } else if home && (s.net.state != .on || s.net.dashboardLink == nil || s.net.phone == nil) {
                title = "Ready on your local network"
                detail = "Your phone can connect while it's on the same Wi-Fi."
            } else if s.net.phoneOnline {
                title = phone == "devices" ? "Your devices are online" : "Your \(phone) is online"
                detail = "Open the dashboard on \(phone == "devices" ? "one of them" : "it") to connect."
            } else {
                symbol = "checkmark.shield.fill"
                title = "This Mac is ready"
                detail = "Turn on Tailscale on your \(phone) to connect."
            }
        }
        // Only for a Mac that was set up. One that starts again by itself, or isn't set up yet, just needs a look.
        let noDashboard = ![.missing, .starting, .on].contains(s.net.state) || s.net.state == .on && (s.dashboard == .off || s.dashboard == .on && !s.dashboardAnswering)
        unreachable = s.inApplications && s.dashboardInstalled && !s.telegramOn && noDashboard && !home
    }
}

/// The boxes behind the quick actions.
enum Extra { case code, link, lan }

enum Switch: String, CaseIterable, Identifiable {
    case dashboard, telegram, keepAwake
    var id: String { rawValue }
    var service: Service { self == .dashboard ? .dashboard : self == .telegram ? .telegram : .keepAwake }
    var title: String { self == .dashboard ? "Dashboard" : self == .telegram ? "Telegram bot" : "Keep awake" }
    var symbol: String { self == .dashboard ? "macwindow" : self == .telegram ? "paperplane.fill" : "cup.and.saucer.fill" }
}

@MainActor final class Model: ObservableObject {
    @Published var snap: Snapshot?
    @Published var busy: Set<String> = []           // what is being changed right now
    @Published var problem: String?                 // the last thing that failed, in plain words
    @Published var problemLogs: String?
    @Published var confirmOff: Switch?
    @Published var extra: Extra?                    // which quick action is open
    @Published var code = ""                        // the sign-in code being shown
    @Published var copied: String?
    @Published var atLogin = false
    @Published var guideStep: String?               // the step opened by hand; nil follows the first one left
    @Published var guideCode = false                // the guide is showing the sign-in code
    @Published var phoneConnected = UserDefaults.standard.bool(forKey: "phoneConnected") {
        didSet { UserDefaults.standard.set(phoneConnected, forKey: "phoneConnected") }
    }
    @Published var botSetup = BotSetup()
    @Published var aiForm = AIForm()
    @Published var aiWorks: AI?   // answered when it was last checked here
    @Published var claudeToken = ""                 // being pasted in the guide
    @Published var update = Update.saved            // a newer version, if there is one
    @Published var checking = false                 // "Check for updates" was chosen and is still waiting
    @Published var updateAnswer: String?            // what it found
    var updateAsked = Date.distantPast
    var botWait: Task<Void, Never>?
    var showGuide: ((Step?) -> Void)?
    var showAbout: (() -> Void)?
    var record: (() -> Void)?
    var closePanel: (() -> Void)?
    @Published var tab = PanelTab.services
    @Published var tools = Tools()                  // read when the second tab is shown
    var onChange: ((Snapshot) -> Void)?
    private var reading = false
    @Published var need: Need?                      // what only a person can do, found by "Fix it"
    @Published var step = ""                        // what "Fix it" is doing now
    @Published var fixAnswer: String?               // "Check and fix" found nothing wrong
    @Published var botAgain = false                 // the bot is set up, but the person wants to connect it again
    @Published var asked: [Permission: Date] = [:]  // when Allow… was pressed
    var failingSince: Date?, repairedAt = Date.distantPast
    var sharedByItself = false, askingToShare = false, askedToShare = Date.distantPast
    @Published var linkTest: LinkTest?              // how the dashboard's link answered the last time it was tried
    @Published var rechecking = false               // the refresh button was pressed

    init() {}
    init(preview: Snapshot) { snap = preview }

    func refresh() {
        guard !reading else { return }
        reading = true
        Task.detached(priority: .userInitiated) {
            let s = Snapshot.read()
            let login = SMAppService.mainApp.status == .enabled
            await MainActor.run {
                self.reading = false
                if self.snap != s { self.snap = s }
                if self.atLogin != login { self.atLogin = login }
                self.onChange?(s)
                self.noticed(s)
            }
        }
    }

    /// The refresh button. It turns for a moment even if the answer comes at once, so it's clear that it looked.
    func recheck() {
        guard !rechecking else { return }
        rechecking = true
        Task {
            func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
            while reading { await pause(0.1) }  // that one began before the press
            refresh()
            await pause(0.6)
            while reading { await pause(0.1) }
            if let net = snap?.net, net.dashboardLink != nil { linkTest = await Task.detached { net.testLink() }.value }
            rechecking = false
        }
    }

    /// Runs slow work off the main thread, then shows the result. `work` returns a message only if it failed.
    func perform(_ key: String, logs: String? = nil, keep: Bool = false, _ work: @escaping @Sendable () -> String?) {
        guard !busy.contains(key) else { return }
        busy.insert(key); problem = nil; problemLogs = nil
        Task.detached(priority: .userInitiated) {
            let failure = work()
            let s = Snapshot.read()
            await MainActor.run {
                self.busy.remove(key)
                if failure == nil && !keep { self.guideStep = nil }  // the guide moves on to the next step
                self.problem = failure
                self.problemLogs = failure == nil ? nil : logs
                self.snap = s
                self.onChange?(s)
            }
        }
    }

    // ---- switches
    func state(_ s: Switch, _ snap: Snapshot) -> ServiceState {
        s == .dashboard ? snap.dashboard : s == .telegram ? snap.telegram : snap.keepAwake
    }
    func isOn(_ s: Switch) -> Bool {
        guard let snap else { return false }
        return state(s, snap) != .off
    }
    func set(_ s: Switch, _ on: Bool) {
        // Turning this off would leave no way in from outside, so ask first.
        if !on, let snap, (s == .telegram && !(snap.dashboardOn && snap.net.dashboardLink != nil)) || (s == .dashboard && !snap.telegramOn) {
            confirmOff = s
            return
        }
        apply(s, on)
    }
    func apply(_ s: Switch, _ on: Bool) {
        confirmOff = nil
        let service = s.service, title = s.title
        perform(s.rawValue, logs: service.logs) {
            if on { return service.start() ? nil : "\(title) didn't start. Its log says why." }
            service.stop(stayOff: true)
            return service.loaded ? "\(title) is still running." : nil
        }
    }
    func restart() {
        guard busy.isEmpty else { return }
        perform("restart", logs: logsFolder) {
            for s in [Service.dashboard, .telegram] where s.loaded {
                s.stop()
                if !s.start() { return "A service didn't start again. Its log says why." }
            }
            return nil
        }
    }

    // ---- the one button that repairs the path
    func fix(_ f: Fix) {
        switch f {
        case .moveApp: moveToApplications()
        case .installTools: installAppleTools()
        case .loginItems:
            need = nil
            open("x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
        case .newBot: need = nil; botAgain = true; showGuide?(.telegram)
        case .getTailscale: install(.tailscale)
        case .addPhone: showGuide?(.phone)
        case .homeWifi: askForLan()
        case .addTools: showGuide?(.extras)
        case .openTailscale:
            if let app = Tailnet.app { NSWorkspace.shared.open(app) }
            else { problem = "Tailscale is on this Mac without its app. Start it the way you installed it, or install the app from tailscale.com." }
        case .repair: repair()
        case .share: repair(share: true)
        case .restartTailscale: restartTailscale()
        case .startDashboard: apply(.dashboard, true)
        case .restart: restart()
        case .showLog: openFolder(Service.dashboard.logs)
        case .keepAwake: apply(.keepAwake, true)
        case .setUp:
            let script = servicesFolder + "/mac-control/install.sh"
            guard FileManager.default.fileExists(atPath: script) else {
                problem = "This copy of Mac Ctrl is incomplete. Download it again."
                return
            }
            perform("fix", logs: logsFolder) {
                if let full = noRoom(500) { return full }
                if let o = portOwner(), !o.ours { return "\(o.name) uses the port that the dashboard needs (\(dashboardURL.port!)). Quit it, then try again." }
                if let failure = Service.dashboard.reinstall() { return failure }
                return repairDashboard { _ in }.map { $0.title + ". " + $0.detail }
            }
        }
    }
    func stopSharing(_ app: SharedApp) {
        perform("port\(app.port)") {
            Tailnet.run(["serve", "--https=\(app.port)", "off"]).0 == 0 ? nil : "Port \(app.port) is still shared. Try again."
        }
    }

    // ---- small actions
    func open(_ link: String) { if let u = URL(string: link) { NSWorkspace.shared.open(u) } }
    func openFolder(_ path: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    private func copy(_ text: String, as name: String, secret: Bool = false) {
        let p = NSPasteboard.general
        p.clearContents()
        p.setString(text, forType: .string)
        if secret { p.setString("", forType: .init("org.nspasteboard.ConcealedType")) }  // clipboard managers skip it
        copied = name
        Task { try? await Task.sleep(nanoseconds: 1_800_000_000); if self.copied == name { self.copied = nil } }
    }
    func copyPlain(_ text: String, as name: String) { copy(text, as: name) }
    func copyLink() { if let l = snap?.net.dashboardLink { copy(l, as: "link") } }
    private func setting(_ name: String) -> String? {
        guard let d = FileManager.default.contents(atPath: "\(home)/.mac-control/config.json"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return j[name] as? String
    }
    var loginToken: String? { setting("token") }

    // ---- quick actions
    func closeExtras() { extra = nil; code = ""; confirmOff = nil; guideCode = false }
    func toggle(_ e: Extra) {
        if extra == e { closeExtras(); return }
        closeExtras()
        if e == .code { guard newCode() else { return } }
        extra = e
    }
    /// A sign-in code, good once for 5 minutes. Same rules as new_login_code in bot.py; use_code in app.py checks it.
    @discardableResult
    func newCode() -> Bool {
        problem = nil; problemLogs = nil
        let letters = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")  // no 0/O or 1/I/L, which look alike
        let new = String((0..<6).map { _ in letters.randomElement()! })
        let file = "\(home)/.mac-control/login-code.json", tmp = file + ".app"
        guard let secret = setting("secret") else { problem = "Couldn't make a code. Set up this Mac first."; return false }
        let mac = HMAC<SHA256>.authenticationCode(for: Data(("login-code:" + new).utf8), using: SymmetricKey(data: Data(secret.utf8)))
        let entry: [String: Any] = ["code": mac.map { String(format: "%02x", $0) }.joined(), "until": Date().timeIntervalSince1970 + 300, "tries": 5]
        guard let d = try? JSONSerialization.data(withJSONObject: entry),
              FileManager.default.createFile(atPath: tmp, contents: d, attributes: [.posixPermissions: 0o600]),
              rename(tmp, file) == 0 else { problem = "Couldn't make a code. Try again."; return false }
        code = new
        Task {  // take it off the screen once it stops working
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            if self.code == new { self.closeExtras() }  // also in the guide
        }
        return true
    }
    func copyCode() { copy(code, as: "code", secret: true) }
    func copyLink(_ app: SharedApp) { copy(app.url, as: "port\(app.port)") }
    /// Opens the dashboard already signed in. The token is swapped for a link that works once, so it never reaches the browser.
    /// tab: the page to open on
    func openDashboard(_ tab: String? = nil) {
        var ask = URLRequest(url: dashboardURL.appendingPathComponent("api/login-link"), timeoutInterval: 4)
        ask.httpMethod = "POST"
        ask.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ask.httpBody = try? JSONSerialization.data(withJSONObject: ["token": loginToken ?? ""])
        Task {
            var link = dashboardURL.absoluteString + (tab.map { "/?tab=" + $0 } ?? "")  // if anything fails, this shows the sign-in page
            if let (d, _) = try? await URLSession.shared.data(for: ask),
               let path = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["path"] as? String { link = dashboardURL.absoluteString + path + (tab.map { "&tab=" + $0 } ?? "") }
            open(link)
        }
    }
    func copyToken() {
        guard let t = loginToken else {
            problem = "There's no login token yet. Set up this Mac first."
            return
        }
        copy(t, as: "token", secret: true)
    }
    func setAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { problem = "macOS didn't allow that. Check Login Items in System Settings." }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}
