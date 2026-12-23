// axscreen: tells the bot what is really on the screen, so it can judge a click by the button's own name.
//   axscreen front          app, window, and the field that has the cursor
//   axscreen list           the same, plus everything visible in that window: things to click, and text
//   axscreen at X Y         the same, plus the thing under that point
//   axscreen list X Y       only the menu that is open at that point, such as after a right-click; without one, as "list"
//   axscreen hover X Y      point there without clicking
//   axscreen drag X Y X Y   drag from the first point to the second
//   axscreen scroll X Y N   scroll at that point (N > 0 is up)
//   axscreen bar            what is in the app's menus, without opening them
//   axscreen record D NOT   prints what the owner clicks and types, one line of JSON each, until its input is closed. Pictures go
//                           into the folder D, but never of an app whose name matches NOT
// Needs the Accessibility permission, which it gets from Mac Ctrl when the bot starts it.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ScreenCaptureKit

func get(_ e: AXUIElement, _ a: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
}
func text(_ e: AXUIElement, _ a: String) -> String { ((get(e, a) as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
func element(_ e: AXUIElement, _ a: String) -> AXUIElement? {
    guard let v = get(e, a), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}
func secure(_ e: AXUIElement) -> Bool { text(e, "AXSubrole") == "AXSecureTextField" || text(e, "AXRole") == "AXSecureTextField" }
func names(_ e: AXUIElement) -> [String] {
    var attrs = ["AXTitle", "AXDescription", "AXHelp", "AXPlaceholderValue"]
    if ["AXStaticText", "AXButton", "AXMenuItem"].contains(text(e, "AXRole")) { attrs.append("AXValue") }
    var out = attrs.map { text(e, $0) }
    if let t = element(e, "AXTitleUIElement") { out += [text(t, "AXValue"), text(t, "AXTitle")] }
    return NSOrderedSet(array: out.filter { !$0.isEmpty }).array as? [String] ?? []
}
func childNames(_ e: AXUIElement, _ depth: Int) -> [String] {
    guard depth > 0, let kids = get(e, "AXChildren") as? [AXUIElement] else { return [] }
    return kids.prefix(12).flatMap { names($0) + childNames($0, depth - 1) }
}
func frame(_ e: AXUIElement) -> CGRect? {
    guard let p = get(e, "AXPosition"), let s = get(e, "AXSize"), CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &pt); AXValueGetValue(s as! AXValue, .cgSize, &sz)
    return CGRect(origin: pt, size: sz)
}
/// Every path of elements under the point, deepest last. Apps like Slack only name the container when asked directly.
func under(_ e: AXUIElement, _ p: CGPoint, _ depth: Int, _ budget: inout Int) -> [[AXUIElement]] {
    guard depth > 0, budget > 0, var kids = get(e, "AXChildren") as? [AXUIElement] else { return [[e]] }
    // Lists such as Slack's sidebar nest rows outside their parent's frame; the flat list has them all.
    if ["AXOutline", "AXTable"].contains(text(e, "AXRole")), let rows = get(e, "AXRows") as? [AXUIElement], !rows.isEmpty { kids = rows }
    var paths: [[AXUIElement]] = []
    for k in kids where budget > 0 {
        budget -= 1
        guard let f = frame(k), f.contains(p) || f.isEmpty && text(k, "AXRole") == "AXGroup" else { continue }
        for path in under(k, p, depth - 1, &budget) where frame(path.last!)?.contains(p) ?? false { paths.append([e] + path) }
    }
    return paths.isEmpty ? [[e]] : paths
}
/// What is around it, such as its row and the heading of its list: tells two things of the same name apart.
func near(_ e: AXUIElement) -> [String] {
    var found: [String] = [], up = e
    let own = Set(names(e))
    for level in 0..<8 where found.count < 6 {
        guard let next = element(up, "AXParent"), !["AXWindow", "AXApplication"].contains(text(next, "AXRole")) else { break }
        up = next
        found += names(up)
        if level < 2 { found += childNames(up, 1) }
    }
    let tidy = found.map { String($0.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60)) }.filter { !$0.isEmpty && !own.contains($0) }
    return Array((NSOrderedSet(array: tidy).array as? [String] ?? tidy).prefix(6))
}
/// The web page it is in. Without what follows ? or #, which can hold private codes.
func page(_ e: AXUIElement) -> String {
    var up = e, found = ""
    for _ in 0..<60 {
        if text(up, "AXRole") == "AXWebArea", let u = get(up, "AXURL") as? URL, let host = u.host, ["http", "https"].contains(u.scheme ?? "") { found = host + u.path }
        guard let next = element(up, "AXParent") else { break }
        up = next
    }
    return String(found.prefix(200))
}
func editable(_ e: AXUIElement) -> Bool { ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(text(e, "AXRole")) }
let pressable: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
                              "AXMenuBarItem", "AXRow", "AXCell", "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXDisclosureTriangle"]

/// Walks a window and collects what can be seen: named things to click, and text. Stops after a few seconds.
struct Lister {
    var items: [[String: Any]] = [], unnamed = 0, cut = false
    var pages = 0, emptyPages = 0
    var seen = Set<AXUIElement>()
    let deadline = Date().addingTimeInterval(5)

    mutating func walk(_ e: AXUIElement, _ clip: CGRect, _ depth: Int, _ named: Bool) {
        if items.count >= 400 || Date() > deadline { cut = true; return }
        guard depth > 0, seen.insert(e).inserted else { return }
        let role = text(e, "AXRole"), f = frame(e) ?? .zero
        let part = f.intersection(clip)  // the bit that isn't scrolled out of view
        let visible = !part.isNull && part.width >= 4 && part.height >= 4 && part.height >= min(f.height, 12)
        var clip = clip, named = named
        if ["AXScrollArea", "AXWebArea", "AXWindow", "AXSheet"].contains(role), !f.isEmpty {
            if !visible { return }
            clip = part
        }
        if visible && pressable.contains(role) {
            var own = names(e)
            if own.isEmpty { own = Array(childNames(e, 4).prefix(6)) }
            if own.isEmpty && role == "AXMenuItem" {}  // a line between menu items
            else if own.isEmpty && !editable(e) { unnamed += 1 } else {
                var item: [String: Any] = ["role": role, "names": own, "x": Int(part.midX), "y": Int(part.midY)]
                if secure(e) { item["secure"] = true }
                else if editable(e) { item["value"] = String(text(e, "AXValue").prefix(300)) }
                else if ["AXCheckBox", "AXRadioButton"].contains(role), let v = get(e, "AXValue") as? NSNumber { item["on"] = v.boolValue }
                if (get(e, "AXSelected") as? Bool) == true { item["on"] = true }
                if (get(e, "AXEnabled") as? Bool) == false { item["off"] = true }
                items.append(item)
                named = true
            }
            if editable(e) { return }
        } else if visible && !named && (role == "AXStaticText" || role == "AXHeading") {
            let t = [text(e, "AXValue"), text(e, "AXTitle"), text(e, "AXDescription")].first { !$0.isEmpty } ?? ""
            if !t.isEmpty { items.append(["text": String(t.prefix(400)), "x": Int(part.minX), "y": Int(part.midY)]); return }
        }
        if visible && !named && role == "AXImage", let n = names(e).first { items.append(["text": "[picture] " + n, "x": Int(part.midX), "y": Int(part.midY)]) }
        if role == "AXMenuBarItem" && (get(e, "AXSelected") as? Bool) != true { return }  // a closed menu
        var kids = get(e, "AXChildren") as? [AXUIElement] ?? []
        if ["AXOutline", "AXTable"].contains(role), let rows = get(e, "AXRows") as? [AXUIElement] { kids += rows }
        let already = items.count
        for k in kids { walk(k, clip, depth - 1, named) }
        if role == "AXWebArea" { pages += 1; if items.count == already { emptyPages += 1 } }
    }
}
/// What is in the menus of the menu bar, read without opening them. Leaves out the Apple menu and lists of what was used lately.
func menuBar(_ bar: AXUIElement) -> [[String: Any]] {
    let until = Date().addingTimeInterval(1.5), personal = ["history", "bookmarks", "favourites", "favorites", "recent", "services", "window", "profiles", "tab"]
    func skip(_ t: String) -> Bool { personal.contains { t.lowercased().contains($0) } }
    func inside(_ e: AXUIElement, _ depth: Int) -> [String] {
        var found: [String] = []
        for menu in get(e, "AXChildren") as? [AXUIElement] ?? [] where text(menu, "AXRole") == "AXMenu" {
            for item in (get(menu, "AXChildren") as? [AXUIElement] ?? []).prefix(40) {
                if Date() > until || found.count >= 40 { return found }
                let t = text(item, "AXTitle")
                if t.isEmpty { continue }
                let more = depth > 0 && !skip(t) ? inside(item, depth - 1).prefix(12) : []
                found.append(String(t.prefix(50)) + (more.isEmpty ? "" : " > (" + more.joined(separator: ", ") + ")"))
            }
        }
        return found
    }
    return (get(bar, "AXChildren") as? [AXUIElement] ?? []).dropFirst().compactMap { m in
        let t = text(m, "AXTitle")
        return t.isEmpty || skip(t) ? nil : ["menu": t, "items": inside(m, 1)]
    }
}
/// The menu that is open next to a point: on whichever side has room, and a bit away from it above the Dock.
func menu(near p: CGPoint) -> AXUIElement? {
    for far in [12.0, 36, 80, 130] { for (dx, dy) in [(8.0, far), (-8, far), (8, -far), (-8, -far)] {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x + dx), Float(p.y + dy), &hit) == .success, var e = hit else { continue }
        for _ in 0..<8 {
            if text(e, "AXRole") == "AXMenu" { return e }
            guard let up = element(e, "AXParent") else { break }
            e = up
        }
    } }
    return nil
}
/// What is under a point: its role and every name it goes by. "first" is what macOS finds there.
func thing(_ first: AXUIElement, _ p: CGPoint, _ limit: Int) -> [String: Any] {
    var above: [AXUIElement] = [], e = first
    for _ in 0..<6 {
        if pressable.contains(text(e, "AXRole")) { break }
        guard let up = element(e, "AXParent"), !["AXWindow", "AXWebArea", "AXApplication"].contains(text(up, "AXRole")) else { break }
        e = up
        above.insert(up, at: 0)
    }
    var budget = limit, role = "", labels: [String] = [], isSecure = false
    let paths = under(first, p, 30, &budget)
    for path in paths {  // more than one when things overlap: report all their names, so a risky one is never hidden
        let full = above + path
        isSecure = isSecure || full.contains(where: secure)
        if let i = full.lastIndex(where: { pressable.contains(text($0, "AXRole")) }) {
            role = text(full[i], "AXRole")
            labels += full[i...].flatMap(names)
            if labels.isEmpty { labels += childNames(full[i], 4) }
        } else {
            labels += full.suffix(1).flatMap(names)
        }
    }
    if role.isEmpty { role = text(paths.last!.last!, "AXRole") }
    if budget <= 0 { labels = [] }  // too much to check properly: unnamed, so the bot asks
    return ["role": role, "names": Array(NSOrderedSet(array: labels)) as? [String] ?? labels, "secure": isSecure, "overlaps": paths.count] as [String: Any]
}
func mouse(_ type: CGEventType, _ p: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}
func fail(_ m: String) -> Never { print("{\"error\":\"\(m)\"}"); exit(1) }


/// Prints what the owner does. It only listens: nothing is held back or changed. Password boxes are never recorded:
/// macOS doesn't pass on what is typed in them, and the bot is only told that there was one.
/// The pictures of a recording: only the windows of the app that was used, with a ring where it was clicked.
final class Album {
    private let folder: String, not: NSRegularExpression?
    private var count = 0
    private let waiting = DispatchGroup()
    init(_ folder: String, not: String) {
        self.folder = folder
        self.not = try? NSRegularExpression(pattern: not, options: .caseInsensitive)
    }
    func wait() { _ = waiting.wait(timeout: .now() + 3) }
    /// Returns the name the picture will have.
    func take(_ bundle: String, _ app: String, _ p: CGPoint?) -> String? {
        let who = bundle + " " + app
        guard !bundle.isEmpty, let not, not.firstMatch(in: who, range: NSRange(who.startIndex..., in: who)) == nil, count < 300 else { return nil }
        count += 1
        let name = String(format: "%03d.jpg", count)
        waiting.enter()
        Task.detached(priority: .userInitiated) {
            defer { self.waiting.leave() }
            try? await self.save(name, bundle, p)
        }
        return name
    }
    private func save(_ name: String, _ bundle: String, _ p: CGPoint?) async throws {
        // Asked again for every picture, so an app that was just opened is left out too.
        let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let screen = c.displays.first(where: { p.map($0.frame.contains) ?? ($0.displayID == CGMainDisplayID()) }) ?? c.displays.first else { return }
        let area = c.windows.filter { $0.owningApplication?.bundleIdentifier == bundle && $0.frame.width > 1 }.reduce(CGRect.null) { $0.union($1.frame) }.intersection(screen.frame)
        guard area.width > 1, area.height > 1 else { return }
        let others = c.applications.filter { $0.bundleIdentifier != bundle }
        let filter = SCContentFilter(display: screen, excludingApplications: others, exceptingWindows: [])
        let settings = SCStreamConfiguration(), scale = min(2, 1200 / max(area.width, area.height))
        settings.sourceRect = area.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        settings.width = Int(area.width * scale); settings.height = Int(area.height * scale)
        settings.showsCursor = false
        let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings)
        guard let g = CGContext(data: nil, width: shot.width, height: shot.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        g.setFillColor(CGColor(gray: 0.5, alpha: 1)); g.fill(CGRect(x: 0, y: 0, width: shot.width, height: shot.height))
        g.draw(shot, in: CGRect(x: 0, y: 0, width: shot.width, height: shot.height))
        if let p {
            let at = CGPoint(x: (p.x - area.minX) * scale, y: CGFloat(shot.height) - (p.y - area.minY) * scale)
            for (r, colour) in [(18.0, CGColor(gray: 1, alpha: 1)), (16.0, CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))] {
                g.setStrokeColor(colour); g.setLineWidth(3); g.strokeEllipse(in: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r))
            }
        }
        guard let done = g.makeImage(), let d = NSBitmapImageRep(cgImage: done).representation(using: .jpeg, properties: [.compressionFactor: 0.55]) else { return }
        FileManager.default.createFile(atPath: folder + "/" + name, contents: d, attributes: [.posixPermissions: 0o600])
    }
}

final class Recorder {
    private var tap: CFMachPort?
    private var typed = "", typedIn: [String: Any] = [:]
    private var scrolled = 0.0, scrolledAt: [String: Any] = [:]
    private var down: [String: Any]?, downAt = CGPoint.zero
    private var awake = Set<pid_t>(), inPassword = false
    private let everything = AXUIElementCreateSystemWide()
    private let album = CommandLine.arguments.count == 4 ? Album(CommandLine.arguments[2], not: CommandLine.arguments[3]) : nil

    func start() {
        AXUIElementSetMessagingTimeout(everything, 0.6)
        let kinds: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .scrollWheel, .keyDown]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | 1 << CGEventMask($1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, kind, event, me in
            Unmanaged<Recorder>.fromOpaque(me!).takeUnretainedValue().saw(kind, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { fail("no permission to record") }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.look() }
        FileHandle.standardInput.readabilityHandler = { h in  // the bot closes it to stop, and so does its end
            if h.availableData.isEmpty { DispatchQueue.main.async { self.finish() } }
        }
        look()
        wakeAll()
        say(["do": "ready"])
        CFRunLoopRun()
    }
    private func finish() -> Never {
        flush()
        say(pictured(front().merging(["do": "end"]) { $1 }))
        album?.wait()
        exit(0)
    }
    private func say(_ step: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: step, options: [.sortedKeys]) else { return }
        FileHandle.standardOutput.write(d + Data([10]))
    }
    private func about(_ pid: pid_t) -> [String: Any] {
        let a = NSRunningApplication(processIdentifier: pid)
        return ["app": a?.localizedName ?? "", "bundle": a?.bundleIdentifier ?? "", "regular": a?.activationPolicy == .regular]
    }
    private func frontApp() -> pid_t {
        var pid: pid_t = 0
        if let a = element(everything, "AXFocusedApplication") { AXUIElementGetPid(a, &pid) }
        return pid != 0 ? pid : NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    }
    private func front() -> [String: Any] {
        let pid = frontApp()
        var step = about(pid)
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 0.5)
        if let w = element(a, "AXFocusedWindow") { step["window"] = String(text(w, "AXTitle").prefix(120)) }
        if let f = element(a, "AXFocusedUIElement") { let p = page(f); if !p.isEmpty { step["page"] = p } }
        return step
    }
    /// Adds a picture of that app as it is now. Never while a password is being typed.
    private func pictured(_ step: [String: Any], at p: CGPoint? = nil) -> [String: Any] {
        guard let album, !inPassword, !IsSecureEventInputEnabled(), step["secure"] as? Bool != true, !ours(step),
              let bundle = step["bundle"] as? String, let name = album.take(bundle, step["app"] as? String ?? "", p) else { return step }
        return step.merging(["pic": name]) { $1 }
    }
    private func ours(_ step: [String: Any]) -> Bool { (step["bundle"] as? String ?? "").hasPrefix("com.local.maccontrol") }

    /// Apps such as Slack need seconds to name their buttons once asked, so ask every open app right away, not when it comes to the front.
    private func wakeAll() {
        let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier)
        DispatchQueue.global().async {
            for pid in open {
                let a = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(a, 0.5)
                AXUIElementSetAttributeValue(a, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
        }
    }
    /// Does the same for an app opened later. Also notices password boxes.
    private func look() {
        let pid = frontApp()
        if pid != 0, awake.insert(pid).inserted {
            let a = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(a, 1)
            AXUIElementSetAttributeValue(a, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            if ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser"].contains(about(pid)["bundle"] as? String ?? "") {
                AXUIElementSetAttributeValue(a, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }
        let now = element(everything, "AXFocusedUIElement").map(secure) ?? false
        if now && !inPassword { flush(); say(front().merging(["do": "password"]) { $1 }) }
        inPassword = now
    }
    private func spot(_ p: CGPoint) -> [String: Any] {
        var hit: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(everything, Float(p.x), Float(p.y), &hit) == .success, let e = hit else {
            return front().merging(["x": Int(p.x), "y": Int(p.y), "role": "", "names": [String]()]) { $1 }
        }
        AXUIElementGetPid(e, &pid)
        var step = about(pid).merging(["x": Int(p.x), "y": Int(p.y)]) { $1 }.merging(thing(e, p, 1500)) { $1 }
        if let w = element(e, "AXWindow"), let f = frame(w) { step["wx"] = Int(f.minX); step["wy"] = Int(f.minY); step["window"] = String(text(w, "AXTitle").prefix(120)) }
        step["near"] = near(e)
        let address = page(e)
        if !address.isEmpty { step["page"] = address }
        if text(e, "AXRole") == "AXDockItem" { step["names"] = names(e); step["role"] = "AXDockItem"; step["path"] = (get(e, "AXURL") as? URL)?.path ?? "" }
        var inside: [String] = [], up = e  // the menus a menu item is in: they open by pointing, which isn't recorded
        for _ in 0..<12 {
            guard let next = element(up, "AXParent") else { break }
            up = next
            if text(up, "AXRole") == "AXMenuItem", !text(up, "AXTitle").isEmpty { inside.insert(text(up, "AXTitle"), at: 0) }
        }
        if !inside.isEmpty { step["inside"] = inside }
        return step
    }
    private func flush() {
        if !typed.isEmpty { say(pictured(typedIn.merging(["do": "type", "text": typed]) { $1 })) }
        typed = ""
        let lines = Int((scrolled / 50).rounded())
        if lines != 0 { say(scrolledAt.merging(["do": "scroll", "lines": max(-60, min(60, lines))]) { $1 }) }
        scrolled = 0
    }
    func saw(_ kind: CGEventType, _ event: CGEvent) {
        let p = event.location
        switch kind {
        case .leftMouseDown:
            flush()
            down = pictured(spot(p), at: p).merging(["do": "click", "count": Int(event.getIntegerValueField(.mouseEventClickState))]) { $1 }
            downAt = p
            if event.flags.contains(.maskControl) { say(down!.merging(["do": "right_click"]) { $1 }); down = nil }
        case .leftMouseUp:
            guard let from = down else { return }
            down = nil
            if ours(from) { return }
            if hypot(p.x - downAt.x, p.y - downAt.y) < 12 { say(from); return }
            let to = spot(p)
            if to["role"] as? String == "AXMenuItem" {  // pressed on a menu and let go on what is in it
                say(from); say(to.merging(["do": "click", "count": 1]) { $1 })
            } else { say(from.merging(["do": "drag", "to": to]) { $1 }) }
        case .rightMouseDown:
            flush()
            let s = pictured(spot(p), at: p)
            if !ours(s) { say(s.merging(["do": "right_click"]) { $1 }) }
        case .scrollWheel:
            if !typed.isEmpty { flush() }
            if scrolled == 0 { scrolledAt = pictured(spot(p), at: p) }
            if !ours(scrolledAt) { scrolled += event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) }
        case .keyDown: key(event)
        case .tapDisabledByTimeout, .tapDisabledByUserInput: if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        default: break
        }
    }
    private static let named: [Int: String] = [kVK_Return: "return", kVK_ANSI_KeypadEnter: "return", kVK_Escape: "esc", kVK_Tab: "tab", kVK_Delete: "delete",
        kVK_ForwardDelete: "fwd-delete", kVK_UpArrow: "up", kVK_DownArrow: "down", kVK_LeftArrow: "left", kVK_RightArrow: "right", kVK_Home: "home",
        kVK_End: "end", kVK_PageUp: "page-up", kVK_PageDown: "page-down", kVK_Space: "space", kVK_F1: "f1", kVK_F2: "f2", kVK_F3: "f3", kVK_F4: "f4",
        kVK_F5: "f5", kVK_F6: "f6", kVK_F7: "f7", kVK_F8: "f8", kVK_F9: "f9", kVK_F10: "f10", kVK_F11: "f11", kVK_F12: "f12"]
    private func key(_ event: CGEvent) {
        guard !IsSecureEventInputEnabled(), !inPassword, let e = NSEvent(cgEvent: event) else { return }
        if scrolled != 0 { flush() }
        let code = Int(e.keyCode), flags = e.modifierFlags, name = Self.named[code]
        let command = flags.contains(.command) || flags.contains(.control)
        if !command, name == "delete", !flags.contains(.option), !typed.isEmpty { typed.removeLast(); return }  // a corrected typo
        if !command, name == nil || name == "space", let c = e.characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ $0.value >= 32 && !(0xF700...0xF8FF).contains($0.value) }) {
            if typed.isEmpty {
                let f = element(everything, "AXFocusedUIElement")
                if f.map(secure) ?? false { look(); return }
                typedIn = front().merging(["role": f.map { text($0, "AXRole") } ?? "", "names": f.map(names) ?? []]) { $1 }
                if ours(typedIn) { return }
            }
            typed += c
            return
        }
        guard let k = name ?? e.characters(byApplyingModifiers: [])?.lowercased(), !k.isEmpty else { return }
        flush()
        let mods = [(NSEvent.ModifierFlags.command, "cmd"), (.control, "ctrl"), (.option, "alt"), (.shift, "shift")].filter { flags.contains($0.0) }.map { $0.1 }
        let step = pictured(front())
        if !ours(step) { say(step.merging(["do": "key", "key": (mods + [k]).joined(separator: "+")]) { $1 }) }
    }
}

let args = CommandLine.arguments
guard args.count > 1 else { fail("usage") }
guard AXIsProcessTrusted() else { fail("no accessibility permission") }
var out: [String: Any] = [:]
if args[1] == "record" {
    let recorder = Recorder()
    recorder.start()
    exit(0)
}

if args[1] == "scroll", args.count == 5, let x = Double(args[2]), let y = Double(args[3]), let n = Int32(args[4]) {
    CGWarpMouseCursorPosition(CGPoint(x: x, y: y))
    usleep(50_000)
    for _ in 0..<abs(n) {
        CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: n > 0 ? 5 : -5, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
    usleep(200_000)
    print("{\"ok\":true}")
    exit(0)
}

if args[1] == "hover", args.count == 4, let x = Double(args[2]), let y = Double(args[3]) {
    mouse(.mouseMoved, CGPoint(x: x - 2, y: y)); usleep(50_000)
    mouse(.mouseMoved, CGPoint(x: x, y: y)); usleep(900_000)  // tooltips take a moment
    print("{\"ok\":true}")
    exit(0)
}
if args[1] == "drag", args.count == 6, let x = Double(args[2]), let y = Double(args[3]), let x2 = Double(args[4]), let y2 = Double(args[5]) {
    for s in [SIGTERM, SIGINT, SIGHUP] { signal(s, SIG_IGN) }  // never stop with the button held down
    let a = CGPoint(x: x, y: y), b = CGPoint(x: x2, y: y2)
    mouse(.mouseMoved, a); usleep(80_000)
    mouse(.leftMouseDown, a); usleep(300_000)
    for n in 1...30 {
        let t = Double(n) / 30
        mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)); usleep(16_000)
    }
    usleep(400_000)  // so what is below it notices
    mouse(.leftMouseDragged, b); mouse(.leftMouseUp, b); usleep(200_000)
    print("{\"ok\":true}")
    exit(0)
}

let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
out["locked"] = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
guard let app = NSWorkspace.shared.frontmostApplication else { fail("no front app") }
func describe(app a: NSRunningApplication) { out["app"] = a.localizedName ?? ""; out["bundle"] = a.bundleIdentifier ?? "" }
describe(app: app)
let front = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(front, 2)
AXUIElementSetAttributeValue(front, "AXManualAccessibility" as CFString, kCFBooleanTrue)  // Slack and other Electron apps
let chromium = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser"].contains(app.bundleIdentifier ?? "")
if chromium, (get(front, "AXEnhancedUserInterface") as? Bool) != true {  // without this, these browsers don't name what is inside a page
    AXUIElementSetAttributeValue(front, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    usleep(1_000_000)
}
if let w = element(front, "AXFocusedWindow") {
    out["window"] = text(w, "AXTitle")
    if let f = frame(w) { out["at"] = [Int(f.minX), Int(f.minY)] }
}

if args[1] == "bar" {
    if let bar = element(front, "AXMenuBar") { out["bar"] = menuBar(bar) }
} else if args[1] == "front" || args[1] == "list" {
    if args[1] == "list" {
        let all = CGRect(origin: .zero, size: NSScreen.screens.first?.frame.size ?? .zero)
        var lister = Lister()
        for attempt in 0..<7 {  // an app that was just opened may need a moment
            if attempt > 0 { usleep(500_000) }
            lister = Lister()
            if args.count == 4, attempt < 3, let x = Double(args[2]), let y = Double(args[3]), let open = menu(near: CGPoint(x: x, y: y)) {
                lister.walk(open, all, 12, false)
                if !lister.items.isEmpty { out["menu"] = true; break }
            }
            for k in get(front, "AXChildren") as? [AXUIElement] ?? [] where text(k, "AXRole") == "AXMenu" { lister.walk(k, all, 12, false) }
            if let w = element(front, "AXFocusedWindow") ?? element(front, "AXMainWindow") { lister.walk(w, all, 60, false) }
            let waking = lister.pages == lister.emptyPages && (chromium || lister.pages > 0)
            if waking ? lister.cut : lister.items.count > 8 || attempt >= 3 { break }
        }
        if out["menu"] == nil, let bar = element(front, "AXMenuBar") { lister.walk(bar, all, 12, false) }
        out["items"] = lister.items; out["unnamed"] = lister.unnamed; out["cut"] = lister.cut
    }
    for _ in 0..<(args[1] != "list" ? 12 : out["menu"] == nil ? 2 : 0) {  // listing has already woken the app up
        if let f = element(front, "AXFocusedUIElement") {
            out["focus"] = ["role": text(f, "AXRole"), "names": names(f), "secure": secure(f), "editable": editable(f),
                            "value": secure(f) ? "" : String(text(f, "AXValue").prefix(1500))] as [String: Any]
            if editable(f) { break }
        }
        usleep(200_000)
    }
} else if args[1] == "at", args.count == 4, let x = Float(args[2]), let y = Float(args[3]) {
    for attempt in 0..<9 {
        if attempt > 0 { usleep(300_000) }  // the first question wakes up the names in Slack and similar apps
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), x, y, &hit) == .success, let first = hit else { continue }
        var pid: pid_t = 0
        AXUIElementGetPid(first, &pid)
        let found = NSRunningApplication(processIdentifier: pid)
        if attempt == 0, found?.bundleIdentifier?.hasPrefix("com.local.maccontrol") == true {  // the agent's own cursor may be in the way
            DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.local.maccontrol.cursor"), object: nil, userInfo: ["kind": "hide"], deliverImmediately: true)
            continue
        }
        if let owner = found { describe(app: owner) }
        let target = thing(first, CGPoint(x: CGFloat(x), y: CGFloat(y)), 4000)
        out["target"] = target
        out["near"] = near(first)
        if !((target["names"] as? [String]) ?? []).isEmpty { break }
    }
} else if args[1] != "at" { fail("usage") }
guard let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]) else { fail("json") }
print(String(data: data, encoding: .utf8)!)
