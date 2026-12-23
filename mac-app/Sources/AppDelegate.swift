// The menu bar icon and the solid window under it that holds the panel.
import AppKit
import SwiftUI

/// The logo in one colour: the ctrl key. With room for a dot, its top right corner is cut out around it.
func statusIcon(dot: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        NSColor.black.set()
        NSBezierPath(roundedRect: NSRect(x: 1.5, y: 1.5, width: 15, height: 15), xRadius: 4, yRadius: 4).fill()
        NSGraphicsContext.current?.compositingOperation = .destinationOut  // the sign is cut out of the key
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 5.5, y: 7.4)); p.line(to: NSPoint(x: 9, y: 10.9)); p.line(to: NSPoint(x: 12.5, y: 7.4))
        p.lineWidth = 1.7; p.lineCapStyle = .round; p.lineJoinStyle = .round
        p.stroke()
        if dot {
            let c = 9 + StatusDot.offset, r = StatusDot.size / 2 + 1.3
            NSBezierPath(ovalIn: NSRect(x: c - r, y: c - r, width: 2 * r, height: 2 * r)).fill()
        }
        return true
    }
    image.isTemplate = true
    return image
}

/// The dot on the menu bar icon. A view of its own, because macOS draws the icon itself in one colour.
final class StatusDot: NSView {
    static let size: CGFloat = 6.4, offset: CGFloat = 5.8   // from the middle of the icon, to the right and up
    var color: NSColor? { didSet { isHidden = color == nil; needsDisplay = true } }
    override func draw(_ r: NSRect) { color?.setFill(); NSBezierPath(ovalIn: bounds).fill() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }  // clicks belong to the icon

    func add(to button: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        button.addSubview(self)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size), heightAnchor.constraint(equalToConstant: Self.size),
            centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: Self.offset),
            centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: -Self.offset)])
    }
}

/// A window without a title bar or arrow. Its background is drawn by Panel, so nothing behind it shows through.
final class PanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }  // Esc
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var item: NSStatusItem!
    private let dot = StatusDot()
    private var window: PanelWindow?
    private var closedAt = Date.distantPast
    private var guide: NSWindow?
    private var about: NSWindow?
    private let model = Model()
    private var timer: Timer?
    private var greeted = false, lookingForNew = false
    private lazy var cursor = CursorWindow()
    private lazy var recorder = RecordWindow()

    /// Never visible in a menu bar app, but without it Cmd+V and Cmd+W do nothing in the setup guide.
    private func addShortcuts() {
        let edit = NSMenu(title: "Edit"), file = NSMenu(title: "File"), main = NSMenu()
        for (name, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                    ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: name, action: action, keyEquivalent: key)
        }
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for m in [NSMenu(title: "Mac Ctrl"), file, edit] {
            let holder = NSMenuItem()
            holder.submenu = m
            main.addItem(holder)
        }
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        Replaced.remember()
        let opened = Date(), updated = Replaced.isNewVersion, worked = Permission.worked  // before anything looks again
        addShortcuts()
        Theme.apply()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = statusIcon(dot: false)
        if let b = item.button { dot.add(to: b) }
        item.button?.action = #selector(toggle)
        item.button?.target = self
        model.showGuide = { [weak self] in self?.openGuide($0) }
        model.showAbout = { [weak self] in self?.openAbout() }
        model.closePanel = { [weak self] in self?.window?.close() }
        model.record = { [weak self] in self?.window?.close(); self?.recorder.rec.start() }
        model.onChange = { [weak self] s in self?.show(s) }
        #if !PREVIEW
        // The released app and a developer's own build share the services, so only the one opened last stays open.
        for id in ["com.local.maccontrol", "com.local.maccontrol.dev"] {  // also an older copy of this one, still open after an update
            for other in NSRunningApplication.runningApplications(withBundleIdentifier: id) where other.processIdentifier != getpid() { other.terminate() }
        }
        #endif
        // Point existing services at this app. One that is running through another copy is started again below.
        let moved = [Service.dashboard, .telegram].filter { $0.routeThroughApp() }
        for s in [Service.dashboard, .telegram, .keepAwake] { s.comeBackByItself() }
        model.perform("start", keep: true) {  // as a change in progress, so Quit can't cross it
            #if !PREVIEW
            if runsFromApplications { Signature.forgetOldSwitches(); if updated { Signature.forgetBroken(worked: worked) } }
            #endif
            moveFromOldName()
            for s in moved where s.loaded { s.stop(); _ = s.start() }
            startWhatQuitStopped()
            // Replaced without quitting: the services still run through the old app
            if updated && runsFromApplications { for s in [Service.dashboard, .telegram] where s.startedAt.map({ $0 < opened }) ?? false { s.stop(); _ = s.start() } }
            // A macOS or Python update may have taken away the Python a service runs on
            if runsFromApplications { for s in [Service.dashboard, .telegram] where s.installed && s.loaded && !s.pythonWorks && !AppleTools.trouble().missing { _ = s.reinstall() } }
            return nil
        }
        model.refresh()
        model.lookForUpdate()
        rest()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(moveCursor), name: Cursor.news, object: nil, suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(recording), name: RecordNews.name, object: nil, suspensionBehavior: .deliverImmediately)
    }

    /// The bot started or stopped recording: see Record.swift.
    @objc private func recording(_ n: Notification) {
        guard let i = n.userInfo, let state = i["state"] as? String else { return }
        recorder.rec.heard(state, i["text"] as? String ?? "")
    }

    /// The bot is about to click, scroll or type: see Cursor.swift.
    @objc private func moveCursor(_ n: Notification) {
        guard let i = n.userInfo, let kind = i["kind"] as? String else { return }
        var point: CGPoint?
        if let x = i["x"] as? Double, let y = i["y"] as? Double { point = CGPoint(x: x, y: y) }
        cursor.show(kind, point)
    }

    private func schedule(every seconds: Double) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.refresh(); self.model.lookForUpdate(); self.openNewVersion()
                if self.window != nil { self.model.loadTools() }
                if seconds < 60, self.window == nil, self.guide == nil, !Permission.asking { self.rest() }
            }
        }
    }
    /// Opening the new version while the old one is open only reaches the old one.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { openNewVersion(); return true }
    private func openNewVersion() {
        guard !lookingForNew else { return }
        lookingForNew = true
        Task {
            while !model.busy.isEmpty { try? await Task.sleep(nanoseconds: 500_000_000) }  // it may still be starting the services
            let ready = await Task.detached { Replaced.ready }.value
            lookingForNew = false
            if ready, model.busy.isEmpty { Replaced.openNew(); NSApp.terminate(nil) }
        }
    }

    /// With no window open. The panel closes when System Settings comes to the front, so keep looking while a permission is being allowed.
    private func rest() { schedule(every: Permission.asking ? 4 : 60) }

    /// System Settings offers "Quit & Reopen" when a permission is turned on, and the reopening sometimes doesn't happen.
    /// Opening an app that is open already does nothing.
    func applicationWillTerminate(_ n: Notification) {
        guard Permission.asking, runsFromApplications else { return }
        for id in ["com.local.maccontrol", "com.local.maccontrol.dev"] where id != Bundle.main.bundleIdentifier {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { return }  // that one took over
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 3; exec /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
    }

    private func show(_ s: Snapshot) {
        let reach = s.reach
        item.button?.image = statusIcon(dot: !reach.ok)
        dot.color = reach.ok ? nil : NSColor(reach.color)
        item.button?.toolTip = appName + ": " + reach.title
        item.button?.setAccessibilityLabel(appName + (reach.ok ? "" : reach.unreachable ? ", can't be reached" : ", needs attention"))
        #if PREVIEW
        if !greeted {
            greeted = true; open()
            if CommandLine.arguments.contains("--guide") {  // pastes into the token box the way a person would
                Task { @MainActor in
                    openGuide(.telegram)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    model.snap?.telegramInstalled = false
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    func box(_ v: NSView?) -> NSSecureTextField? {
                        if let f = v as? NSSecureTextField { return f }
                        for c in v?.subviews ?? [] { if let f = box(c) { return f } }
                        return nil
                    }
                    let field = box(guide?.contentView)
                    guide?.makeFirstResponder(field)
                    let board = NSPasteboard.general, old = board.string(forType: .string)
                    board.clearContents(); board.setString("pasted", forType: .string)
                    let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: guide?.windowNumber ?? 0, context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
                    let handled = NSApp.mainMenu?.performKeyEquivalent(with: key) ?? false
                    board.clearContents(); if let old { board.setString(old, forType: .string) }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    print("box", field != nil, "Cmd+V handled", handled, "pasted", model.botSetup.token == "pasted", "panel closed", window == nil)
                    if CommandLine.arguments.contains("--quit") { exit(0) }
                }
            }
            if CommandLine.arguments.contains("--about") {  // opens About the way the gear menu does, and closes it with Cmd+W
                Task { @MainActor in
                    model.showAbout?()
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    let seen = about?.isVisible == true && about?.isKeyWindow == true, size = about?.frame.size ?? .zero
                    about?.performClose(nil)
                    let gone = about?.isVisible == false
                    model.showAbout?()
                    print("opens", seen, size, "| panel closed", window == nil, "| closes", gone, "| opens again", about?.isVisible == true); exit(0)
                }
            }
            if CommandLine.arguments.contains("--clicks") {  // presses the icon like a person would, and reports
                Task { @MainActor in
                    func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
                    var said = ["opens \(window != nil)"]
                    await wait(1); item.button?.performClick(nil); said.append("icon closes it \(window == nil)")
                    await wait(1); item.button?.performClick(nil); said.append("icon opens it \(window != nil)")
                    await wait(1); window?.resignKey(); item.button?.performClick(nil); said.append("real click on the icon closes it \(window == nil)")
                    await wait(1); item.button?.performClick(nil)
                    let top = window?.frame.maxY ?? 0, height = window?.frame.height ?? 0
                    model.extra = .link; await wait(1)
                    said.append("grows down \((window?.frame.height ?? 0) > height && abs((window?.frame.maxY ?? 0) - top) < 1)")
                    window?.cancelOperation(nil); said.append("Esc closes it \(window == nil)")
                    print(said.joined(separator: "\n")); exit(0)
                }
            }
        }
        #endif
        // Right after installing, open something by itself, since a new menu bar icon is easy to miss.
        if !greeted { greeted = true; if !s.inApplications || !s.dashboardInstalled { openGuide() } else if Permission.asking && Permission.askedInGuide { openGuide(.permissions) } else if !s.missing.isEmpty || Permission.asking { open() } }
    }

    @objc private func toggle() {
        if let window { window.close(); return }
        // Clicking the icon while the panel is open closes it first, because the panel loses focus: don't reopen it.
        if Date().timeIntervalSince(closedAt) > 0.3 { open() }
    }

    private func open() {
        guard window == nil else { return }
        model.closeExtras()
        model.updateAnswer = nil
        model.loadTools()
        let host = NSHostingController(rootView: Panel(model: model))
        host.sizingOptions = .preferredContentSize
        let w = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: Panel.width, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false            // only so the rounded corners are clean
        w.backgroundColor = .clear
        w.hasShadow = true
        w.level = .statusBar
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.hidesOnDeactivate = false
        w.contentViewController = host
        w.setContentSize(host.view.fittingSize)
        w.delegate = self
        window = w
        place()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        model.refresh()
        schedule(every: 4)
    }

    /// The setup guide, in an ordinary window that stays open while the person works through System Settings.
    private func openGuide(_ step: Step? = nil) {
        window?.close()
        model.guideStep = step?.rawValue
        ClaudeSignIn.guideOpen = true
        if guide == nil {
            let height = min(680, (NSScreen.main?.visibleFrame.height ?? 800) - 80)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Guide.width, height: height), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Setup guide"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.backgroundColor = NSColor(Color.paper)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: Guide(model: model))
            w.contentMinSize = NSSize(width: Guide.width, height: 360)
            w.contentMaxSize = NSSize(width: Guide.width, height: 2000)
            w.delegate = self
            w.center()
            guide = w
        }
        NSApp.activate(ignoringOtherApps: true)
        guide?.makeKeyAndOrderFront(nil)
        model.refresh()
        schedule(every: 4)
    }

    private func openAbout() {
        window?.close()
        if about?.isVisible != true { model.problem = nil; model.updateAnswer = nil }
        if about == nil {
            let host = NSHostingController(rootView: About(model: model))
            host.sizingOptions = .preferredContentSize  // grows if it has to say why something failed
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.title = "About " + appName
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.backgroundColor = NSColor(Color.paper)
            w.isReleasedWhenClosed = false
            about = w
        }
        if about?.isVisible != true { about?.center() }
        NSApp.activate(ignoringOtherApps: true)
        about?.makeKeyAndOrderFront(nil)
        model.refresh()
    }

    /// Just below the menu bar icon, and always fully on its screen.
    private func place() {
        guard let w = window, let b = item.button, let bar = b.window else { return }
        let icon = bar.convertToScreen(b.convert(b.bounds, to: nil))
        let screen = (bar.screen ?? NSScreen.main)?.visibleFrame ?? icon
        let x = min(max(icon.midX - w.frame.width / 2, screen.minX + 8), screen.maxX - w.frame.width - 8)
        let top = NSPoint(x: x, y: icon.minY - 6)
        if abs(w.frame.minX - top.x) > 0.5 || abs(w.frame.maxY - top.y) > 0.5 { w.setFrameTopLeftPoint(top) }
    }
    func windowDidResize(_ n: Notification) { if n.object as? NSWindow === window { place(); window?.invalidateShadow() } }  // the panel grows downwards
    func windowDidResignKey(_ n: Notification) { if n.object as? NSWindow === window, window?.attachedSheet == nil { window?.close() } }
    func windowWillClose(_ n: Notification) {
        if n.object as? NSWindow === guide {
            guide = nil
            ClaudeSignIn.guideOpen = false
            model.forgetBot()
            if window == nil { rest() }
            return
        }
        window?.delegate = nil
        window = nil
        closedAt = Date()
        if guide == nil { rest() }
    }
}
