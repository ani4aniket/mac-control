#if PREVIEW
// Draws every state of the panel to PNG files: ./build.sh --preview <folder>
import AppKit
import SwiftUI

@MainActor func renderPreviews(to folder: String) -> Never {
    if folder == "--read" {  // prints what this Mac looks like right now; changes nothing
        let s = Snapshot.read()
        print(s.reach, "| dashboard", s.dashboardOn, "telegram", s.telegramOn, "awake", s.keepAwakeOn, "apps", s.net.apps.map { "\($0.title):\($0.port):\($0.running)" }, "phone", s.net.phone ?? "-", s.net.phoneOnline, "missing", s.missing.map(\.rawValue), "restart", s.restartNeeded)
        exit(0)
    }
    if folder == "--ask" {  // shows the question; whatever is clicked, the test names and pretend home keep it harmless
        guard ProcessInfo.processInfo.environment["MC_LABEL"] != nil, home.contains("scratchpad") else { exit(1) }
        _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory)
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(0) }
        Model(preview: Snapshot()).askToUninstall()
        exit(0)
    }
    if folder == "--uninstall" {  // only ever on a pretend home and app
        guard ProcessInfo.processInfo.environment["MC_LABEL"] != nil, home.contains("scratchpad") else { print("refused"); exit(1) }
        print(uninstall(app: URL(fileURLWithPath: CommandLine.arguments[2]), everything: CommandLine.arguments.contains("--everything")) ?? "ok")
        exit(0)
    }
    if folder == "--quit-all" || folder == "--reopen" {  // only ever on test services in a pretend home
        let env = ProcessInfo.processInfo.environment
        guard env["MC_LABEL"] != nil, env["MC_TMUX"] != nil, home.contains("scratchpad") else { print("refused"); exit(1) }
        if folder == "--reopen" { startWhatQuitStopped(); print("reopened") } else { print("terminals", SharedTerminal.count, "|", stopEverything() ?? "ok") }
        exit(0)
    }
    if folder == "--ask-quit" {  // shows the question; whatever is clicked only touches test services
        guard ProcessInfo.processInfo.environment["MC_LABEL"] != nil, ProcessInfo.processInfo.environment["MC_TMUX"] != nil, home.contains("scratchpad") else { exit(1) }
        _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory)
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { exit(0) }
        Model(preview: Snapshot()).askToQuit()
        exit(0)
    }
    if folder == "--choose" {  // "I chose folders", start to finish, in a pretend home
        guard home.contains("scratchpad") else { print("refused"); exit(1) }
        let m = Model(preview: Snapshot())
        func show(_ what: String) { print(what, "| saved", Folders.saved, "| missing", Permission.missing().map(\.rawValue), "|", m.problem ?? "no problem") }
        show("before"); m.useChosenFolders()
        while m.busy.contains("folders") { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        show("after"); exit(0)
    }
    if folder == "--record" {
        _ = NSApplication.shared
        for (n, r) in [Recording(.on(Date().addingTimeInterval(-42))), Recording(.naming(9)), Recording(.naming(9), hint: "You already have a workflow called “Morning report”. Send another name."), Recording(.saved("Morning report")), Recording(.problem("The Telegram bot didn't answer. Turn it on in Mac Ctrl, then try again."))].enumerated() {
            for dark in [false, true] {
                let v = NSHostingView(rootView: RecordView(rec: r)); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                v.frame = NSRect(origin: .zero, size: v.fittingSize); v.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: rep)
                try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(CommandLine.arguments[2])/record-\(n)-\(dark ? "dark" : "light").png"))
            }
        }
        exit(0)
    }
    if folder == "--draw-cursor" {
        _ = NSApplication.shared
        for k in ["click", "type"] { CursorWindow().draw(k, to: CommandLine.arguments[2] + "/cursor-\(k).png") }
        exit(0)
    }
    if folder == "--chosen" { let t = Date(); print(Control.chosen(), "in", Date().timeIntervalSince(t), "s"); exit(0) }
    if folder == "--trust" {  // would this installer be opened?
        print(Package.isTrusted(URL(fileURLWithPath: CommandLine.arguments[2])))
        exit(0)
    }
    if folder == "--bot" {  // the whole Telegram setup, against a pretend Telegram
        let m = Model(preview: Snapshot())
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        m.botSetup.token = "hello"; m.checkBot(); print("nonsense:", m.problem ?? "accepted")
        m.botSetup.token = "99999:" + String(repeating: "b", count: 35); m.checkBot(); wait(1); print("unknown token:", m.problem ?? "accepted")
        m.botSetup.token = " 12345:" + String(repeating: "a", count: 35) + "\n"; m.checkBot(); wait(1); print("bot:", m.botSetup.bot, "| person:", m.botSetup.person?.name ?? "waiting")
        wait(3); print("then:", m.botSetup.person?.name ?? "waiting"); m.notMe(); wait(5); print("not me, then:", m.botSetup.person?.name ?? "waiting")
        m.finishBot(); wait(6); print("finished:", m.problem ?? "ok", "| token forgotten:", m.botSetup.token.isEmpty)
        exit(0)
    }
    if folder == "--claude-token" {  // only ever in a pretend home
        guard ProcessInfo.processInfo.environment["MC_LABEL"] != nil, home.contains("scratchpad") else { print("refused"); exit(1) }
        let m = Model(preview: Snapshot())
        func go(_ t: String) { m.claudeToken = t; m.saveClaudeToken(); while m.busy.contains("claudeToken") { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3)); print(m.problem ?? "saved", "| box empty:", m.claudeToken.isEmpty, "| ticked:", m.snap!.claudeToken) }
        go("hello"); go("12345:" + String(repeating: "a", count: 35)); go(" sk-ant-oat01-" + String(repeating: "x", count: 40) + "\n  " + String(repeating: "y", count: 40) + "\n")
        exit(0)
    }
    if folder == "--ai" {  // only ever in a pretend home, with a pretend service at MC_AI
        guard home.contains("scratchpad"), let at = ProcessInfo.processInfo.environment["MC_AI"] else { print("refused"); exit(1) }
        let m = Model(preview: Snapshot())
        func go(_ what: String, _ ai: AI, _ f: AIForm) { m.aiForm = f; m.use(ai); while m.busy.contains("ai") { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.2)); print(what, "->", m.problem ?? "saved", "| in use:", AI.chosen.rawValue, "| key:", BotSettings.value("OTHER_AI_API_KEY")) }
        go("no address", .other, AIForm()); go("not encrypted", .other, AIForm(address: "http://example.com/v1", model: "m")); go("no model", .other, AIForm(address: at + "/v1"))
        go("wrong key", .other, AIForm(key: "bad", address: at + "/v1", model: "m")); go("good key", .other, AIForm(key: " go\nod ", address: at + "/v1/chat/completions", model: "m"))
        go("other model, key kept", .other, AIForm(address: at + "/v1/", model: "m2")); go("other address, key not sent", .other, AIForm(address: at + "/v2", model: "m"))
        for (what, key) in [("saved key works", "good"), ("saved key was blocked", "bad")] {
            _ = BotSettings.save([("OTHER_AI_API_KEY", key), ("OTHER_AI_ADDRESS", at + "/v1")]); m.checkAI(.other); while m.busy.contains("aiCheck") { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.2)); print(what, "->", m.problem ?? "works", "| shown:", m.aiWorks?.rawValue ?? "-")
        }
        go("empty key", .openai, AIForm()); go("back to Claude", .claude, AIForm())
        exit(0)
    }
    if folder == "--update" {  // asks a pretend GitHub
        for (a, b) in [("2.10", "2.9"), ("2.14", "2.14"), ("2.13", "2.14"), ("3.0", "2.99"), ("2.14.1", "2.14")] { print(a, "newer than", b, Update.isNewer(a, than: b)) }
        let m = Model(preview: Snapshot())
        m.lookForUpdate(now: true)
        while m.checking { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        print(m.update.map { "\($0.version) | \($0.news)" } ?? "nothing", "|", m.updateAnswer ?? "-", "| next try in", Int((6 * 3600 + m.updateAsked.timeIntervalSinceNow) / 60), "min")
        exit(0)
    }
    if folder == "--signature" {  // pretend launches: which switches are cleared
        UserDefaults.standard.removeObject(forKey: "signature")
        for (what, s, gone) in [("first launch, two missing", "A", [Permission.accessibility, .disk]), ("opened again, one missing", "A", [.disk]), ("new signature, all work", "B", []),
                                ("new signature, all missing", "C", Permission.allCases), ("no signature", "", Permission.allCases)] {
            var cleared: [String] = []; Signature.forgetOldSwitches(s, missing: { gone }, reset: { cleared.append($0) }); print(what, "->", cleared)
        }
        for (what, worked, answers) in [("update, all still work", Permission.allCases, [[], []]), ("update, one broke", Permission.allCases, [[.disk], [.disk]]), ("update, only slow to answer", Permission.allCases, [[.disk], []]),
                                        ("update, was never allowed", [.screen], [[.disk], [.disk]])] as [(String, [Permission], [[Permission]])] {
            var cleared: [String] = [], left = answers; Signature.forgetBroken(worked: worked, missing: { left.removeFirst() }, pause: 0, reset: { cleared.append($0) }); print(what, "->", cleared)
        }
        print("this build:", Signature.now); UserDefaults.standard.removeObject(forKey: "signature"); exit(0)
    }
    if folder == "--repair" { tryRepairs(); exit(0) }
    if folder == "--repair-here" { print(repairConnection(share: false) { print($0) } ?? "nothing to do"); exit(0) }  // never shares
    if folder == "--services" { print(repairServices { print("  " + $0) }.map { "\($0.title) | \($0.detail) [\($0.button)]" } ?? "nothing left to do"); exit(0) }
    if folder == "--set-up" { print(Service.dashboard.reinstall() ?? "set up"); exit(0) }
    if folder == "--cause" { print(Cause.of(String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self))?.rawValue ?? "none"); exit(0) }
    if folder == "--brew" { print(brewInstall(["tmux"], have: { tool("tmux") != nil }, log: "tools.log", what: "The tools couldn't be installed.") ?? "installed"); exit(0) }
    if folder == "--report" { print(Tailnet.report(Snapshot.read())); exit(0) }
    if folder == "--tailscale" { let t = Tailnet.read(); print(t.state, "|", t.state == .on ? t.host : t.trouble.0, "| uses", Tailnet.cli ?? "-"); exit(0) }
    if folder == "--code" {  // makes a real sign-in code and prints it, to check it against the dashboard
        let m = Model(preview: Snapshot())
        print(m.newCode() ? m.code : m.problem ?? "failed")
        exit(0)
    }
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let host = "my-mac.example.ts.net"
    let homeWifi = Lan(on: true, works: true, link: "https://my-mac.local:8788", link2: "https://192.168.1.20:8788", fingerprint: Array(repeating: "A1B2", count: 16).joined(separator: " "))
    let good = Snapshot(net: Tailnet(state: .on, host: host, phone: "iPhone", dashboardLink: "https://" + host))
    func with(_ f: (inout Snapshot) -> Void) -> Snapshot { var s = good; f(&s); return s }
    func model(_ s: Snapshot, _ f: (Model) -> Void = { _ in }) -> Model { let m = Model(preview: s); f(m); return m }
    let news = Update(Data(#"{"tag_name":"v2.15","assets":[{"name":"a.dmg","state":"uploaded"}],"body":"- **Talk to the agent:** x\n- **Voice messages:** y"}"#.utf8))
    let states: [(String, Model)] = [
        ("01-ready", model(with { $0.net.openOn = "iPhone" })),
        ("01b-online", model(good)),
        ("01d-home", model(with { $0.net = Tailnet(); $0.lan = homeWifi })),
        ("01f-lan-on", model(with { $0.lan = homeWifi }) { $0.extra = .lan }),
        ("01e-home-paused", model(with { $0.net = Tailnet(); $0.lan = Lan(on: true) })),
        ("01c-computer", model(with { $0.net.openOn = "Your device" })),
        ("02-scan", model(good) { $0.extra = .link }),
        ("03-apps", model(with { $0.net.apps = [.init(port: 3000, url: "https://\(host):3000", running: true, name: "web-frontend"), .init(port: 8000, url: "", running: true), .init(port: 5173, url: "", running: false)] })),
        ("04-may-sleep", model(with { $0.keepAwake = .off })),
        ("05-tailscale-off", model(with { $0.net = Tailnet(state: .off) })),
        ("05b-signed-out", model(with { $0.net = Tailnet(state: .signedOut) }) { $0.rechecking = true }),
        ("05c-silent", model(with { $0.net = Tailnet(state: .silent) })),
        ("05d-fixing", model(with { $0.net = Tailnet(state: .off) }) { $0.busy = ["repair"]; $0.step = "Connecting Tailscale…" }),
        ("05h-all-works", model(with { _ in }) { $0.fixAnswer = "Everything that is set up works." }),
        ("05i-tools-broken", model(with { $0.hasTools = false; $0.toolsCause = .tools; $0.dashboard = .waiting; $0.dashboardAnswering = false })),
        ("05j-in-the-way", model(with { $0.dashboard = .off; $0.dashboardAnswering = false }) { $0.need = Need(title: "Another program is in the way", detail: "Python uses the port that the dashboard needs (8787). Quit it, then try again.", button: "Try again") }),
        ("05k-allow-again", model(with { $0.missing = [.screen, .accessibility] }) { $0.asked = [.screen: Date(timeIntervalSinceNow: -60)] }),
        ("05e-sign-in", model(with { $0.net = Tailnet(state: .signedOut) }) { $0.need = Need(title: "Sign in to Tailscale", detail: "Use the same account as on your phone. Mac Ctrl goes on by itself after that.", button: "Open Tailscale", state: .signedOut) }),
        ("05f-link-works", model(good) { $0.linkTest = .works }),
        ("05g-https", model(with { $0.net.https = false })),
        ("06-dashboard-off", model(with { $0.dashboard = .off })),
        ("07-not-shared", model(with { $0.net.dashboardLink = nil })),
        ("08-no-phone", model(with { $0.net.phone = nil; $0.telegramInstalled = false; $0.telegram = .off })),
        ("09-permissions", model(with { $0.missing = Permission.allCases })),
        ("10-set-up", model(with { $0.dashboardInstalled = false; $0.dashboard = .off; $0.telegramInstalled = false; $0.telegram = .off; $0.net = Tailnet() })),
        ("11-move", model(with { $0.inApplications = false; $0.dashboardInstalled = false; $0.dashboard = .off })),
        ("12-last-way-in", model(with { $0.net = Tailnet(state: .off) }) { $0.confirmOff = .telegram }),
        ("13-failed", model(with { $0.telegram = .off }) { $0.problem = "Telegram didn't start. Its log says why."; $0.problemLogs = "/" }),
        ("15-code", model(good) { $0.extra = .code; $0.code = "K7M4QX" }),
        ("16-phone-offline", model(with { $0.net.phoneOnline = false })),
        ("17-restart-needed", model(with { $0.restartNeeded = true })),
        ("18-starting-again", model(with { $0.dashboard = .waiting; $0.telegram = .waiting })),
        ("19-not-responding", model(with { $0.dashboardAnswering = false })),
        ("21-tools", model(good) { $0.tab = .tools; $0.tools = Tools(workflows: [.init(id: "1", name: "Morning report", steps: 9), .init(id: "2", name: "Send the invoice", steps: 14)]) }),
        ("22-tools-empty", model(good) { $0.tab = .tools }),
        ("23-tools-no-bot", model(with { $0.telegramInstalled = false; $0.telegram = .off }) { $0.tab = .tools }),
        ("24-tools-many", model(good) { $0.tab = .tools; $0.tools = Tools(workflows: (1...9).map { .init(id: String($0), name: "Workflow with quite a long name \($0)", steps: $0) }) }),
        ("20-update", model(good) { $0.update = news }),
        ("14-working", model(with { $0.dashboard = .off }) { $0.busy = ["dashboard"] }),
    ]
    for dark in [true, false] {
        for (name, m) in states {
            let v = NSHostingView(rootView: Panel(model: m).environment(\.controlActiveState, .key))
            v.frame.size = v.fittingSize
            let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: v.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            w.contentView = v
            w.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            v.layoutSubtreeIfNeeded()
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(dark ? "dark" : "light").png"))
            w.orderOut(nil)
        }
    }
    func fresh(_ f: (inout Snapshot) -> Void) -> Snapshot {
        with { $0.dashboardInstalled = false; $0.dashboard = .off; $0.telegramInstalled = false; $0.telegram = .off; $0.keepAwake = .off; $0.net = Tailnet()
               $0.missing = Permission.allCases; $0.hasBrew = false; $0.hasTmux = false; $0.hasCliclick = false; $0.hasClaude = false; $0.hasVoice = false; f(&$0) }
    }
    func on(_ s: inout Snapshot) { s.dashboardInstalled = true; s.dashboard = .on }
    let guides: [(String, Model)] = [
        ("g1-set-up", model(fresh { _ in })),
        ("g2-tailscale", model(fresh { on(&$0) })),
        ("g3-share", model(fresh { on(&$0); $0.hasBrew = true; $0.hasTmux = true; $0.hasCliclick = true; $0.net = Tailnet(state: .on, host: host) }) { $0.problem = "Accept on the Tailscale page that just opened, then share again." }),
        ("g4-phone", model(fresh { on(&$0); $0.hasBrew = true; $0.hasTmux = true; $0.hasCliclick = true; $0.net = Tailnet(state: .on, host: host, dashboardLink: "https://" + host) })),
        ("g5-permissions", model(with { $0.missing = [.accessibility, .disk]; $0.keepAwake = .off })),
        ("g5b-folders", model(with { $0.missing = [.screen]; $0.apps = ["Finder", "Notes", "Safari"]; $0.folders = ["Desktop", "Documents", "Downloads"] })),
        ("g6-connect", model(good) { $0.phoneConnected = false; $0.code = "K7M4QX"; $0.guideCode = true }),
        ("g7-homebrew", model(fresh { on(&$0); $0.hasBrew = false })),
        ("g9-later", model(with { $0.net = good.net; $0.missing = Permission.allCases; $0.keepAwake = .off; $0.neverSleeps = false; $0.hasBrew = false; $0.hasTmux = false; $0.hasCliclick = false }) { $0.phoneConnected = true }),
        ("g8-done", model(good) { $0.phoneConnected = true; $0.guideStep = "none" }),
        ("h1-bot-token", model(with { $0.telegramInstalled = false; $0.telegram = .off }) { $0.guideStep = "telegram" }),
        ("h2-bot-wait", model(with { $0.telegramInstalled = false; $0.telegram = .off }) { $0.guideStep = "telegram"; $0.botSetup = BotSetup(token: "x", bot: "my_mac_bot") }),
        ("h3-bot-person", model(with { $0.telegramInstalled = false; $0.telegram = .off }) { $0.guideStep = "telegram"; $0.botSetup = BotSetup(token: "x", bot: "my_mac_bot", person: .init(id: 1, name: "Sam Lee (@samlee)")) }),
        ("h4-claude", model(with { $0.claudeSignedIn = false }) { $0.guideStep = "claude" }),
        ("h5-all", model(good) { $0.guideStep = "none" }),
    ]
    let look: NSAppearance.Name = ProcessInfo.processInfo.environment["MC_DARK"] == nil ? .aqua : .darkAqua
    // One picture per step, for the setup page in docs/
    func open(_ change: (inout Snapshot) -> Void, _ set: (Model) -> Void = { _ in }) -> Model { model(with { $0.net = good.net; change(&$0) }, set) }
    let steps: [(String, Step, Model)] = [
        ("move", .move, open { $0.inApplications = false }),
        ("tools", .tools, open { $0.hasTools = false }),
        ("dashboard", .setUp, open { $0.dashboardInstalled = false; $0.dashboard = .off }),
        ("homebrew", .extras, open { $0.hasBrew = false; $0.hasTmux = false; $0.hasCliclick = false }),
        ("extras", .extras, open { $0.hasTmux = false; $0.hasCliclick = false }),
        ("tailscale", .tailscale, open { $0.net = Tailnet() }),
        ("tailscale-done", .tailscale, open { _ in }),
        ("tailscale-signed-out", .tailscale, open { $0.net = Tailnet(state: .signedOut) }),
        ("share", .share, open { $0.net = Tailnet(state: .on, host: host) }),
        ("phone", .phone, open { $0.net.phone = nil }),
        ("permissions", .permissions, open { $0.missing = [.accessibility, .disk] }),
        ("awake", .awake, open { $0.keepAwake = .off }),
        ("connect", .connect, open({ _ in }) { $0.phoneConnected = false; $0.code = "K7M4QX"; $0.guideCode = true }),
        ("telegram-token", .telegram, open { $0.telegramInstalled = false; $0.telegram = .off }),
        ("telegram-start", .telegram, open({ $0.telegramInstalled = false; $0.telegram = .off }) { $0.botSetup = BotSetup(token: "x", bot: "my_mac_bot") }),
        ("telegram-you", .telegram, open({ $0.telegramInstalled = false; $0.telegram = .off }) { $0.botSetup = BotSetup(token: "x", bot: "my_mac_bot", person: .init(id: 1, name: "Sam Lee (@samlee)")) }),
        ("claude-install", .claude, open({ $0.hasClaude = false; $0.claudeSignedIn = false }) { $0.aiForm.pick = .claude }),
        ("ai-none", .claude, open { $0.hasClaude = false; $0.claudeSignedIn = false }),
        ("keep-none", .claudeToken, open { $0.hasClaude = false; $0.claudeSignedIn = false }),
        ("keep-picked", .claudeToken, open({ _ in }) { $0.aiForm.pick = .gemini; $0.snap = $0.asPicked($0.snap!) }),
        ("claude-sign-in", .claude, open { $0.claudeSignedIn = false }),
        ("claude-token", .claudeToken, open { _ in }),
        ("ai-chatgpt", .claude, open { $0.ai = .openai; $0.aiFilledIn = false }),
        ("ai-ollama", .claude, open { $0.ai = .ollama; $0.aiFilledIn = false }),
        ("ai-other", .claude, open { $0.ai = .other }),
        ("voice", .voice, open { $0.hasVoice = false }),
        ("voice-working", .voice, open({ $0.hasVoice = false }) { $0.busy = ["voice"] }),
        ("voice-homebrew", .voice, open { $0.hasVoice = false; $0.hasBrew = false }),
        ("voice-no-bot", .voice, open { $0.telegramInstalled = false; $0.telegram = .off }),
        ("keep-chatgpt", .claudeToken, open({ $0.ai = .openai }) { $0.aiWorks = .openai }),
        ("keep-ollama", .claudeToken, open { $0.ai = .ollama }),
        ("claude-token-saved", .claudeToken, open { $0.claudeToken = true }),
    ]
    for (name, step, m) in steps {
        let number = Step.needed.firstIndex(of: step).map { $0 + 1 }
        let v = NSHostingView(rootView: Card { StepRow(model: m, step: step, snap: m.snap!, number: number, open: true).padding(.vertical, 4) }
            .font(.system(size: 12)).frame(width: 408).padding(6).foregroundStyle(Color.ink).background(Color.paper))
        v.frame.size = v.fittingSize
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: v.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: look); w.contentView = v; w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/step-\(name).png"))
        w.orderOut(nil)
    }
    for (name, m) in guides {
        let v = NSHostingView(rootView: Guide(model: m).frame(height: 830))
        v.frame.size = NSSize(width: Guide.width, height: 830)
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: v.frame.size), styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: look); w.contentView = v; w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        w.orderOut(nil)
    }
    let abouts: [(String, Model)] = [("about", model(good)), ("about-update", model(good) { $0.update = news }), ("about-latest", model(good) { $0.updateAnswer = "You have the latest version." }), ("about-failed", model(good) { $0.problem = "com.local.tg-agent didn't stop, so nothing was removed. Try again." }), ("about-disk-image", model(with { $0.inApplications = false }))]
    for (name, m) in abouts {
        let v = NSHostingView(rootView: About(model: m))
        v.frame.size = v.fittingSize
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: v.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: look); w.contentView = v; w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        w.orderOut(nil)
    }
    // The menu bar icon the way macOS shows it, eight times as large: ready, needs a look, unreachable
    let bar = NSImage(size: NSSize(width: 3 * 24 * 8, height: 24 * 8), flipped: false) { r in
        let dark = look == .darkAqua
        (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill(); r.fill()
        for (n, reach) in [with { _ in }.reach, with { $0.missing = [.disk] }.reach, with { $0.dashboard = .off; $0.telegram = .off }.reach].enumerated() {
            let box = NSRect(x: CGFloat(n * 24 + 3) * 8, y: 3 * 8, width: 18 * 8, height: 18 * 8)
            let tinted = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { q in
                statusIcon(dot: !reach.ok).draw(in: q); (dark ? NSColor.white : .black).setFill(); q.fill(using: .sourceIn); return true
            }
            tinted.draw(in: box)
            let d = StatusDot.size * 8, c = (9 + StatusDot.offset) * 8
            if !reach.ok { NSAppearance(named: look)!.performAsCurrentDrawingAppearance { NSColor(reach.color).setFill() }; NSBezierPath(ovalIn: NSRect(x: box.minX + c - d / 2, y: box.minY + c - d / 2, width: d, height: d)).fill() }
        }
        return true
    }
    try! NSBitmapImageRep(data: bar.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/menu-bar.png"))
    let dots: [(String, Snapshot)] = [("ready", good), ("new Mac", with { $0.dashboardInstalled = false; $0.dashboard = .off; $0.telegram = .off }), ("not in Applications", with { $0.inApplications = false }),
        ("both off", with { $0.dashboard = .off; $0.telegram = .off }), ("dashboard off, bot on", with { $0.dashboard = .off }), ("restarting itself, no bot", with { $0.dashboard = .waiting; $0.telegram = .off }),
        ("no answer, no bot", with { $0.dashboardAnswering = false; $0.telegram = .off }), ("Tailscale off, no bot", with { $0.net = Tailnet(state: .off); $0.telegram = .off }), ("Tailscale off, bot on", with { $0.net = Tailnet(state: .off) }),
        ("may sleep", with { $0.keepAwake = .off; $0.neverSleeps = false }), ("permission missing", with { $0.missing = [.screen] })]
    for (n, s) in dots { print(n.padding(toLength: 28, withPad: " ", startingAt: 0), s.reach.ok ? "no dot" : s.reach.unreachable ? "RED" : "orange") }
    exit(0)
}

/// "Fix it" on pretend Macs: what it does, and where it stops.
func tryRepairs() {
    let page = "To enable, visit:\n\n  https://login.tailscale.com/f/serve?node=abc"
    func go(_ name: String, _ first: Tailnet.State, linked: Bool = true, share: Bool = true, taken: Set<Int> = [], app: Bool = true, answers: Bool = true, https: Bool = true, address: Bool = false, home: Bool = false,
            tests: [LinkTest] = [.works], serve: (Int32, String) = (0, ""), starts: Bool = true, after: [String: Tailnet.State] = [:]) {
        var t = Tailnet(state: first), did: [String] = [], up = answers, left = tests, waited = 0.0
        t.https = https
        if linked && first == .on { t.dashboardLink = "https://x" }
        func became(_ what: String) { did.append(what); if let s = after[what] { t.state = s; if s == .on && linked { t.dashboardLink = "https://x" } } }
        let h = Hands(read: { t }, taken: { taken }, run: { a, _ in
            became(a[0])
            if a[0] == "serve" { did[did.count - 1] += " " + a[3]; if serve.0 == 0 && serve.1.isEmpty { t.dashboardLink = "https://x" }; return serve }
            return (0, "")
        }, openApp: { if app { became("open app") }; return app }, openPage: { did.append("page " + $0.path) }, hasAddress: { address }, services: { _ in
            if !up { did.append("start dashboard"); up = starts }
            return up ? nil : Need(title: "The dashboard doesn't start", detail: "", button: "Show log")
        }, home: { home }, test: { _ in left.count > 1 ? left.removeFirst() : left[0] }, wait: { waited += $0 })
        let need = repairConnection(h, share: share) { _ in }
        print(name.padding(toLength: 34, withPad: " ", startingAt: 0), did.joined(separator: ", "), "=>", need.map { "\($0.title) [\($0.button)]" } ?? "DONE", "(\(Int(waited)) s)")
    }
    let s = Snapshot(net: Tailnet(state: .on))
    func by(_ name: String, _ before: Bool = false, _ change: (inout Snapshot) -> Void = { _ in }) { var x = s; change(&x); print("shares by itself, " + name + ":", Model.sharesNow(x, before: before)) }
    by("never shared"); by("shared before, now off", true); by("shared already") { $0.net.dashboardLink = "https://x" }; by("Tailscale off") { $0.net.state = .off }
    by("dashboard not answering") { $0.dashboardAnswering = false }; by("not set up") { $0.dashboardInstalled = false }; by("not in Applications") { $0.inApplications = false }
    go("all fine", .on)
    go("off", .off, after: ["up": .on])
    go("off, opening it is enough", .off, after: ["open app": .on])
    go("off, will not connect", .off)
    go("off, but another copy connected", .off, address: true)
    go("app closed", .silent, after: ["open app": .on])
    go("app closed, then off", .silent, after: ["open app": .off, "up": .on])
    go("never answers", .silent)
    go("no app, does not run", .silent, app: false)
    go("signed out", .signedOut)
    go("signed out, no app", .signedOut, app: false, after: ["up": .signedOut])
    go("waits for approval", .unapproved)
    go("other account", .otherUser)
    go("not installed", .missing)
    go("not installed, home Wi-Fi on", .missing, home: true)
    go("stuck starting", .starting)
    go("dashboard dead", .on, answers: false)
    go("dashboard will not start", .on, answers: false, starts: false)
    go("not shared", .on, linked: false)
    go("not shared, not agreed yet", .on, linked: false, share: false)
    go("address taken", .on, linked: false, taken: [443])
    go("all taken", .on, linked: false, taken: [443, 8443, 10000])
    go("sharing needs OK", .on, linked: false, serve: (1, page))
    go("sharing fails", .on, linked: false, serve: (1, "Warning: x\nsomething broke"))
    go("no HTTPS", .on, https: false, tests: [.certificate])
    go("certificate comes", .on, tests: [.certificate, .certificate, .works])
    go("certificate never comes", .on, tests: [.certificate])
    go("link cannot be tested here", .on, tests: [.unreachable])
    go("everything wrong at once", .silent, linked: false, taken: [443], answers: false, tests: [.certificate, .works], after: ["open app": .off, "up": .on])
}
#endif
