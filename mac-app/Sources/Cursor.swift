// The agent's own cursor: shows on the screen where the Telegram agent clicks, scrolls and types.
// It only draws. The bot runs `Mac Ctrl --cursor click 400 300` just before it clicks; that tells the menu bar app,
// which moves the cursor there, and returns when it has arrived.
import AppKit

enum Cursor {
    static let key = "showCursor", news = Notification.Name("com.local.maccontrol.cursor")
    static let glide = 0.45, stays = 8.0  // seconds
    static let words = ["click": "Click", "double": "Double-click", "right": "Right-click", "drag": "Drag", "hover": "Point", "scroll": "Scroll", "type": "Typing", "key": "Key press", "hide": ""]
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// "--cursor click 400 300", or without a place: "--cursor type"
    static func send(_ args: [String]) {
        guard on, let kind = args.first, words[kind] != nil else { return }
        var info: [String: Any] = ["kind": kind]
        if args.count == 3, let x = Double(args[1]), let y = Double(args[2]) { info["x"] = x; info["y"] = y }
        DistributedNotificationCenter.default().postNotificationName(news, object: nil, userInfo: info, deliverImmediately: true)
        Thread.sleep(forTimeInterval: info["x"] == nil ? 0.1 : glide + 0.05)
    }
}

/// A small see-through window with the arrow. Clicks go straight through it.
@MainActor final class CursorWindow {
    static let size: CGFloat = 170, tip = CGPoint(x: 50, y: 120)  // where in the window it points, from the bottom left
    private let window: NSPanel
    private let ring = CAShapeLayer(), arrow = CAShapeLayer(), tag = CALayer(), word = CATextLayer()
    private var hiding: DispatchWorkItem?
    private var place: CGPoint?  // from the bottom left of the first screen

    init() {
        let box = NSRect(x: 0, y: 0, width: Self.size, height: Self.size), tip = Self.tip
        window = NSPanel(contentRect: box, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.level = .screenSaver  // above menus and full-screen apps
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.setAccessibilityElement(false)
        window.alphaValue = 0
        let view = NSView(frame: box), root = CALayer()
        view.layer = root
        view.wantsLayer = true
        window.contentView = view

        let color = NSColor(srgbRed: 0.49, green: 0.30, blue: 1, alpha: 1).cgColor, scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        ring.path = CGPath(ellipseIn: CGRect(x: -20, y: -20, width: 40, height: 40), transform: nil)
        ring.position = tip
        ring.fillColor = color.copy(alpha: 0.25); ring.strokeColor = color; ring.lineWidth = 2.5; ring.opacity = 0
        let p = CGMutablePath()
        p.addLines(between: [(0, 0), (0, -27), (6.3, -21), (10.8, -31), (16, -28.7), (11.5, -19), (20, -18.6)].map { CGPoint(x: $0.0, y: $0.1) })
        p.closeSubpath()
        arrow.path = p; arrow.position = tip
        arrow.fillColor = color; arrow.strokeColor = .white; arrow.lineWidth = 2; arrow.lineJoin = .round
        arrow.shadowOpacity = 0.35; arrow.shadowRadius = 3; arrow.shadowOffset = CGSize(width: 0, height: -2)
        tag.backgroundColor = color; tag.cornerRadius = 9
        word.fontSize = 11; word.font = NSFont.systemFont(ofSize: 11, weight: .semibold); word.foregroundColor = .white
        word.alignmentMode = .center; word.contentsScale = scale
        tag.addSublayer(word)
        for l in [ring, arrow, tag] { l.contentsScale = scale; root.addSublayer(l) }
    }

    func show(_ kind: String, _ point: CGPoint?) {
        guard kind != "hide" else { hiding?.cancel(); window.orderOut(nil); window.alphaValue = 0; return }
        guard Cursor.on, let text = Cursor.words[kind] else { return }
        let height = NSScreen.screens.first?.frame.height ?? 0  // AppKit counts from the bottom
        let from = window.alphaValue > 0 ? place ?? NSEvent.mouseLocation : NSEvent.mouseLocation
        let to = point.map { CGPoint(x: $0.x, y: height - $0.y) } ?? place ?? from
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || point == nil
        label(text, left: to.x + Self.size - Self.tip.x > (NSScreen.screens.first { $0.frame.contains(to) }?.frame.maxX ?? .infinity))
        place = to
        window.setFrame(frame(at: calm ? to : from), display: true)
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.15
            window.animator().alphaValue = 1
        }
        if !calm {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = Cursor.glide
                c.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.15, 1)
                window.animator().setFrame(frame(at: to), display: true)
            }
        }
        if ["click", "double", "right"].contains(kind) { for n in 0..<(kind == "double" ? 2 : 1) { press(after: Cursor.glide + 0.18 * Double(n)) } }
        hiding?.cancel()
        let later = DispatchWorkItem { [weak self] in self?.fade() }
        hiding = later
        DispatchQueue.main.asyncAfter(deadline: .now() + Cursor.stays, execute: later)
    }

    private func frame(at p: CGPoint) -> NSRect { NSRect(x: p.x - Self.tip.x, y: p.y - Self.tip.y, width: Self.size, height: Self.size) }

    /// The arrow dips and a ring spreads from its tip.
    private func press(after wait: Double) {
        let start = CACurrentMediaTime() + wait
        func add(_ layer: CALayer, _ path: String, _ values: [Double], _ time: Double) {
            let a = CAKeyframeAnimation(keyPath: path)
            a.values = values; a.duration = time; a.beginTime = start
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(a, forKey: "\(path) \(wait)")
        }
        add(arrow, "transform.scale", [1, 0.8, 1], 0.25)
        add(ring, "transform.scale", [0.3, 1.6], 0.5)
        add(ring, "opacity", [1, 0], 0.5)
    }

    private func label(_ text: String, left: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let w = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width.rounded(.up) + 16
        tag.frame = CGRect(x: left ? max(0, Self.tip.x - w + 6) : Self.tip.x + 19, y: Self.tip.y - 48, width: w, height: 18)
        word.frame = CGRect(x: 0, y: 2, width: w, height: 14)
        word.string = text
        CATransaction.commit()
    }

    private func fade() {
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.4
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in MainActor.assumeIsolated { if let w = self?.window, w.alphaValue == 0 { w.orderOut(nil) } } })
    }

    #if PREVIEW
    func draw(_ kind: String, to file: String) {  // for a look without putting it on the screen
        label(Cursor.words[kind] ?? "", left: false); if kind == "click" { ring.opacity = 1 }
        let n = Int(Self.size) * 2
        let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 0.92, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: n, height: n)); c.scaleBy(x: 2, y: 2)
        window.contentView!.layer!.render(in: c)
        try? NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
    }
    #endif
}
