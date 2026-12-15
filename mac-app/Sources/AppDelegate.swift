// The menu bar icon and the solid window under it that holds the panel.
import AppKit
import SwiftUI

/// The Mac mini symbol. When something needs attention, a dot sits in a notch cut out of its corner.
func statusIcon(attention: Bool) -> NSImage {
    let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
    let base = (NSImage(systemSymbolName: "macmini", accessibilityDescription: nil)
        ?? NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil)!).withSymbolConfiguration(config)!
    let size = NSSize(width: max(22, base.size.width + 4), height: 18)
    let image = NSImage(size: size, flipped: false) { r in
        base.draw(at: NSPoint(x: (r.width - base.size.width) / 2, y: (r.height - base.size.height) / 2), from: .zero, operation: .sourceOver, fraction: 1)
        if attention {
            let dot = NSRect(x: r.width - 7, y: r.height - 8, width: 6, height: 6)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -2, dy: -2)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = attention ? "Mac Control, needs attention" : "Mac Control"
    return image
}

/// A window without a title bar or arrow. Its background is drawn by Panel, so nothing behind it shows through.
final class PanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }  // Esc
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var item: NSStatusItem!
    private var window: PanelWindow?
    private var closedAt = Date.distantPast
    private var guide: NSWindow?
    private let model = Model()
    private var timer: Timer?
    private var greeted = false

    /// Never visible in a menu bar app, but without it Cmd+V and Cmd+W do nothing in the setup guide.
    private func addShortcuts() {
        let edit = NSMenu(title: "Edit"), file = NSMenu(title: "File"), main = NSMenu()
        for (name, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                    ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: name, action: action, keyEquivalent: key)
        }
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for m in [NSMenu(title: "Mac Control"), file, edit] {
            let holder = NSMenuItem()
            holder.submenu = m
            main.addItem(holder)
        }
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        addShortcuts()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = statusIcon(attention: false)
        item.button?.action = #selector(toggle)
        item.button?.target = self
        model.showGuide = { [weak self] in self?.openGuide($0) }
        model.onChange = { [weak self] s in self?.show(s) }
        // Point existing services at this app (takes effect the next time each one starts).
        Service.dashboard.routeThroughApp()
        Service.telegram.routeThroughApp()
        for s in [Service.dashboard, .telegram, .keepAwake] { s.comeBackByItself() }
        model.refresh()
        schedule(every: 60)
    }

    private func schedule(every seconds: Double) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
    }

    private func show(_ s: Snapshot) {
        let attention = !s.reach.ok
        item.button?.image = statusIcon(attention: attention)
        item.button?.toolTip = "Mac Control: " + s.reach.title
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
        if !greeted { greeted = true; if !s.inApplications || !s.dashboardInstalled { openGuide() } else if !s.missing.isEmpty { open() } }
    }

    @objc private func toggle() {
        if let window { window.close(); return }
        // Clicking the icon while the panel is open closes it first, because the panel loses focus: don't reopen it.
        if Date().timeIntervalSince(closedAt) > 0.3 { open() }
    }

    private func open() {
        guard window == nil else { return }
        model.closeExtras()
        let host = NSHostingController(rootView: Panel(model: model))
        host.sizingOptions = .preferredContentSize
        let w = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: Panel.width, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false            // only so the rounded corners are clean
        w.backgroundColor = .clear
        w.hasShadow = true
        w.appearance = NSAppearance(named: .darkAqua)  // the purple design is dark in light mode too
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
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(Color(hex: 0x2F2B45))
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
            if window == nil { schedule(every: 60) }
            return
        }
        window?.delegate = nil
        window = nil
        closedAt = Date()
        if guide == nil { schedule(every: 60) }
    }
}
