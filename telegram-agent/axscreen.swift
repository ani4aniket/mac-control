// axscreen: tells the bot what is really on the screen, so it can judge a click by the button's own name.
//   axscreen front          app, window, and the field that has the cursor
//   axscreen list           the same, plus everything visible in that window: things to click, and text
//   axscreen at X Y         the same, plus the thing under that point
//   axscreen list X Y       only the menu that is open at that point, such as after a right-click; without one, as "list"
//   axscreen hover X Y      point there without clicking
//   axscreen drag X Y X Y   drag from the first point to the second
//   axscreen scroll X Y N   scroll at that point (N > 0 is up)
// Needs the Accessibility permission, which it gets from Mac Ctrl when the bot starts it.
import AppKit
import ApplicationServices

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
func mouse(_ type: CGEventType, _ p: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}
func fail(_ m: String) -> Never { print("{\"error\":\"\(m)\"}"); exit(1) }

let args = CommandLine.arguments
guard args.count > 1 else { fail("usage") }
guard AXIsProcessTrusted() else { fail("no accessibility permission") }
var out: [String: Any] = [:]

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
if let w = element(front, "AXFocusedWindow") { out["window"] = text(w, "AXTitle") }

if args[1] == "front" || args[1] == "list" {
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
        var above: [AXUIElement] = [], e = first
        for _ in 0..<6 {
            if pressable.contains(text(e, "AXRole")) { break }
            guard let up = element(e, "AXParent"), !["AXWindow", "AXWebArea", "AXApplication"].contains(text(up, "AXRole")) else { break }
            e = up
            above.insert(up, at: 0)
        }
        var budget = 4000, role = "", labels: [String] = [], isSecure = false
        let paths = under(first, CGPoint(x: CGFloat(x), y: CGFloat(y)), 30, &budget)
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
        out["target"] = ["role": role, "names": Array(NSOrderedSet(array: labels)) as? [String] ?? labels, "secure": isSecure, "overlaps": paths.count] as [String: Any]
        if !labels.isEmpty { break }
    }
} else if args[1] != "at" { fail("usage") }
guard let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]) else { fail("json") }
print(String(data: data, encoding: .utf8)!)
