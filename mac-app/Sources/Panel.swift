// The panel under the menu bar icon: a status card with the one thing to do next, then a row for each service
// and shared web app, then quick actions.
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The same paper, ink and grey as the website, in light and dark. Colour is only for status: blue is on or done, amber needs a look, red means unreachable.
extension Color {
    init(hex v: UInt32) { self.init(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { NSColor(Color(hex: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)) })
    }
    static let paper = Color(light: 0xFFFFFF, dark: 0x111113)
    static let card = Color(light: 0xF5F5F6, dark: 0x1A1A1D)
    static let tile = Color(light: 0xE6E6E9, dark: 0x303035)
    static let ink = Color(light: 0x0C0C0E, dark: 0xF5F5F6)
    static let soft = Color(light: 0x626268, dark: 0xA2A2A9)
    static let edge = Color(light: 0xC9C9CE, dark: 0x46464D)
    static let live = Color(light: 0x0A72FF, dark: 0x3D94FF)
    static let fault = Color(light: 0x8A5200, dark: 0xE8AD52)   // readable as text
    static let amber = Color(light: 0xE08A00, dark: 0xF0B04A)   // for dots and symbols
    static let alarm = Color(light: 0xE5342B, dark: 0xFF5A50)   // for the dot when nothing can reach this Mac
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    static let width: CGFloat = 310

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let s = model.snap {
                TopBar(model: model, snap: s)
                VStack(spacing: 6) {
                    StatusCard(model: model, reach: s.reach)
                    if let p = model.problem { Card { Problem(model: model, text: p) } }
                    if model.checking || model.updateAnswer != nil {
                        Card {
                            HStack(spacing: 8) {
                                if model.checking { ProgressView().controlSize(.small) }
                                Text(model.checking ? "Checking for updates…" : model.updateAnswer ?? "").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                        }
                    }
                    if let a = model.fixAnswer, model.need == nil { Card { Text(a).foregroundStyle(Color.soft).frame(maxWidth: .infinity, alignment: .leading).padding(12) } }
                    if let u = model.update { Card { UpdateRow(update: u) } }
                    if s.dashboardInstalled && s.inApplications {
                        if !s.missing.isEmpty { Card { Permissions(model: model, missing: s.missing) } }
                        Card {
                            SectionTitle("Services")
                            ForEach(Switch.allCases) { ServiceRow(model: model, item: $0, snap: s) }
                            Row(dim: s.net.state != .on, title: "Tailscale", note: s.net.state == .on && s.net.dashboardLink != nil && model.linkTest != nil ? (model.linkTest == .works ? "Connected, link works" : model.linkTest == .certificate ? "Connected, but the link isn't ready" : "Connected. Try the link on your phone") : s.net.status, warn: s.net.state != .on || model.linkTest == .certificate) {
                                Image(systemName: "network").font(.system(size: 14, weight: .medium))
                            } control: { RecheckButton(model: model) }
                            Color.clear.frame(height: 5)
                        }
                        if !s.net.apps.isEmpty { Card { WebApps(model: model, apps: s.net.apps) } }
                        Card { QuickActions(model: model, snap: s) }
                    }
                }
                .padding(EdgeInsets(top: 0, leading: 8, bottom: 8, trailing: 8))
            } else {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Checking this Mac…").foregroundStyle(Color.soft) }
                    .frame(maxWidth: .infinity, minHeight: 140)
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.ink)
        .frame(width: Panel.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.paper)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.edge.opacity(0.7), lineWidth: 1) }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).tracking(-0.2)
            .padding(EdgeInsets(top: 11, leading: 12, bottom: 4, trailing: 12)).accessibilityAddTraits(.isHeader)
    }
}

// ------------------------------------------------------------------ top
var appLogo: NSImage {
    #if PREVIEW
    NSImage(contentsOfFile: ProcessInfo.processInfo.environment["MC_ICON"] ?? "") ?? NSImage()
    #else
    NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    #endif
}

struct TopBar: View {
    @ObservedObject var model: Model
    @AppStorage(Cursor.key) private var showCursor = true
    @AppStorage(Update.key) private var lookForUpdates = true
    let snap: Snapshot
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: appLogo).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
            Text(appName).font(.system(size: 14, weight: .semibold)).tracking(-0.2)
            Spacer()
            Button { model.recheck() } label: {
                Group { if model.rechecking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise").font(.system(size: 12.5)) } }
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Color.soft).help("Check everything again").accessibilityLabel("Check everything again")
            Menu {
                Button("Setup guide") { model.showGuide?(nil) }
                if snap.dashboardInstalled { Button("Check and fix everything") { model.repair() }.disabled(!model.busy.isEmpty) }
                Divider()
                if snap.dashboardInstalled {
                    if snap.dashboardOn { Button("Open dashboard") { model.openDashboard() } }
                    Button("Copy login token") { model.copyToken() }
                    Menu("Show logs") {
                        Button("Dashboard") { model.openFolder(Service.dashboard.logs) }
                        if snap.telegramInstalled { Button("Telegram bot") { model.openFolder(Service.telegram.logs) } }
                    }
                    Divider()
                }
                if snap.telegramInstalled { Toggle("Show the agent's cursor", isOn: $showCursor) }
                Toggle("Open at login", isOn: Binding(get: { model.atLogin }, set: { model.setAtLogin($0) }))
                Divider()
                Button("Check for updates") { model.lookForUpdate(now: true) }.disabled(model.checking)
                Toggle("Look for new versions by itself", isOn: $lookForUpdates)
                Divider()
                Button("About \(appName)") { model.showAbout?() }
                Divider()
                Button("Quit…") { model.askToQuit() }
            } label: {
                Image(systemName: model.copied == "token" ? "checkmark" : "gearshape").font(.system(size: 13))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Color.soft).help("Settings").accessibilityLabel("Settings")
        }
        .padding(EdgeInsets(top: 11, leading: 12, bottom: 9, trailing: 10))
    }
}

/// For the moment after something was changed in Tailscale.
struct RecheckButton: View {
    @ObservedObject var model: Model
    var body: some View {
        Button(model.rechecking ? "Checking…" : "Check again") { model.recheck() }.buttonStyle(Pill()).disabled(model.rechecking)
    }
}

struct StatusCard: View {
    @ObservedObject var model: Model
    let reach: Reach

    var body: some View {
        let need = model.need, fixing = model.busy.contains("repair")
        let working = !model.busy.isEmpty && (reach.fix != nil || fixing)
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Circle().fill(need != nil && reach.ok ? Color.amber : reach.color).frame(width: 9, height: 9).offset(y: -2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(fixing ? "Fixing the connection" : need?.title ?? reach.title).font(.system(size: 19, weight: .semibold)).tracking(-0.6)
                    Text(fixing ? model.step : need?.detail ?? reach.detail).foregroundStyle(Color.soft)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            Button { if let f = need?.fix ?? reach.fix { model.fix(f) } else { model.openDashboard() } } label: {
                HStack(spacing: 6) {
                    if working { Busy() }
                    Text(working ? "Working…" : need?.button ?? reach.button)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(Solid(height: 32)).disabled(working).keyboardShortcut(.defaultAction)
            if need != nil && !working {
                Button(model.copied == "report" ? "Copied. It has no names or addresses." : "Copy a report to ask for help") { model.copyReport() }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.soft).frame(maxWidth: .infinity).padding(.top, -4)
            }
        }
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

// ------------------------------------------------------------------ rows
/// A picture tile, two lines of text and a control. Every row in the panel is one of these.
struct Row<Icon: View, Control: View>: View {
    var dim = false
    let title: String, note: String
    var warn = false
    @ViewBuilder let icon: Icon
    @ViewBuilder let control: Control
    @State private var over = false

    var body: some View {
        HStack(spacing: 10) {
            icon.foregroundStyle(dim ? Color.soft : Color.ink).frame(width: 30, height: 30)
                .background(Color.tile.opacity(dim ? 0.6 : 1), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(note).font(.system(size: 11)).foregroundStyle(warn ? AnyShapeStyle(Color.fault) : AnyShapeStyle(Color.soft))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            control
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(Color.ink.opacity(over ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 4)
        .onHover { over = $0 }
    }
}

extension Switch {
    /// The icon's color while the service is on.
    var tint: Color { self == .dashboard ? .purple : self == .telegram ? .cyan : .orange }
}

struct ServiceRow: View {
    @ObservedObject var model: Model
    let item: Switch
    let snap: Snapshot

    var body: some View {
        let state = model.state(item, snap), busy = model.busy.contains(item.rawValue) || model.busy.contains("restart") && item != .keepAwake
        let absent = item == .telegram && !snap.telegramInstalled
        Row(dim: state == .off, title: item.title, note: note(state, absent), warn: state == .waiting) {
            Image(systemName: item.symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(state == .off ? Color.soft : item.tint)
        } control: {
            if busy { ProgressView().controlSize(.small) }
            if absent {
                Button("Set up") { model.showGuide?(.telegram) }.buttonStyle(Pill())
            } else {
                Toggle(item.title, isOn: Binding(get: { state != .off }, set: { model.set(item, $0) }))
                    .toggleStyle(Slide()).disabled(busy)
            }
        }
        if model.confirmOff == item {
            VStack(alignment: .leading, spacing: 8) {
                Text("This is the last way to reach this Mac remotely. You'd have to be here to turn it back on.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Keep on") { model.confirmOff = nil }.buttonStyle(Pill())
                    Button("Turn off", role: .destructive) { model.apply(item, false) }.buttonStyle(Pill())
                }
            }
            .padding(EdgeInsets(top: 4, leading: 50, bottom: 6, trailing: 12))
        }
    }
    private func note(_ s: ServiceState, _ absent: Bool) -> String {
        if s == .waiting { return "Stopped, starting again…" }
        switch item {
        case .dashboard: return s == .on ? "Terminal, screen and web apps" : "Off"
        case .telegram: return absent ? "Control this Mac from a chat" : s == .on ? "Listening for your messages" : "Off"
        case .keepAwake: return s == .on ? "No sleep while plugged in" : snap.neverSleeps ? "Off, but macOS never sleeps" : "Off, so it can sleep when idle"
        }
    }
}

struct WebApps: View {
    @ObservedObject var model: Model
    let apps: [SharedApp]

    var body: some View {
        SectionTitle("Web apps shared with your devices")
        ForEach(apps.prefix(4)) { a in
            Row(dim: !a.running, title: a.title,
                note: !a.running ? "Not running" : a.name.isEmpty ? "Running" : "Port \(String(a.port))") {
                if a.name.isEmpty { Image(systemName: "globe").font(.system(size: 14, weight: .medium)) }
                else { Text(a.name.prefix(1).uppercased()).font(.system(size: 14, weight: .semibold)) }
            } control: {
                if model.busy.contains("port\(a.port)") { ProgressView().controlSize(.small) }
                if a.running {
                    Button("Open") { model.open(a.url) }.buttonStyle(Pill()).help(a.url)
                    Menu {
                        Button("Copy link") { model.copyLink(a) }
                        Button("Stop sharing") { model.stopSharing(a) }
                    } label: {
                        Image(systemName: model.copied == "port\(a.port)" ? "checkmark" : "ellipsis").frame(width: 20, height: 22).contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(Color.soft).accessibilityLabel("More for \(a.title)")
                } else {
                    Button("Stop sharing") { model.stopSharing(a) }.buttonStyle(Pill())
                }
            }
        }
        if apps.count > 4 {
            Text("\(apps.count - 4) more in the dashboard").font(.system(size: 11)).foregroundStyle(Color.soft).padding(.horizontal, 16).padding(.top, 4)
        }
        Color.clear.frame(height: 5)
    }
}

struct Permissions: View {
    @ObservedObject var model: Model
    let missing: [Permission]
    var body: some View {
        SectionTitle("Permissions to allow")
        ForEach(missing) { p in
            Row(title: p.title, note: p.use) {
                Image(systemName: p == .screen ? "rectangle.dashed.badge.record" : p == .accessibility ? "cursorarrow.rays" : "externaldrive.fill")
                    .font(.system(size: 14, weight: .medium))
            } control: {
                AllowButtons(model: model, permission: p)
            }
        }
        Color.clear.frame(height: 5)
    }
}

struct Problem: View {
    @ObservedObject var model: Model
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.amber).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let l = model.problemLogs { Button("Show log") { model.openFolder(l) }.buttonStyle(Pill()) }
            Button { model.problem = nil } label: { Image(systemName: "xmark").font(.system(size: 11)).frame(width: 20, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Color.soft).help("Dismiss").accessibilityLabel("Dismiss")
        }
        .padding(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 8))
    }
}

// ------------------------------------------------------------------ quick actions
struct QuickActions: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    var body: some View {
        VStack(spacing: 6) {
            if model.extra == .code { CodeBox(model: model) }
            if model.extra == .link, let l = snap.net.dashboardLink { LinkBox(model: model, link: l) }
            HStack(spacing: 6) {
                tile("key.fill", "Sign-in code", on: model.extra == .code) { model.toggle(.code) }
                    .disabled(!snap.dashboardOn)
                tile("qrcode", "Scan link", on: model.extra == .link) { model.toggle(.link) }
                    .disabled(snap.net.dashboardLink == nil)
                tile("arrow.clockwise", "Restart", on: false) { model.restart() }
                    .disabled(!model.busy.isEmpty || snap.dashboard == .off && snap.telegram == .off)
                    .help("Restarts the dashboard and Telegram bot")
            }
        }
        .padding(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
    }
    private func tile(_ symbol: String, _ name: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(height: 14)
                Text(name).font(.system(size: 10.5, weight: .medium))
            }
            .frame(maxWidth: .infinity).frame(height: 44)
        }
        .buttonStyle(Tile(on: on)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct CodeBox: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(spacing: 8) {
            Text(model.code).font(.system(size: 23, weight: .semibold, design: .monospaced)).tracking(4).padding(.leading, 4)
                .accessibilityLabel(model.code.map(String.init).joined(separator: " "))
            Text("Type it on the sign-in page. It works once, for 5 minutes.")
                .font(.system(size: 11)).foregroundStyle(Color.soft).multilineTextAlignment(.center)
            HStack {
                Button(model.copied == "code" ? "Copied" : "Copy") { model.copyCode() }.buttonStyle(Pill())
                Button("New code") { model.newCode() }.buttonStyle(Pill())
            }
        }
        .frame(maxWidth: .infinity).padding(9)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct LinkBox: View {
    @ObservedObject var model: Model
    let link: String
    var body: some View {
        HStack(spacing: 14) {
            QRCode(link: link, size: 84, label: "Code for the dashboard link")
            VStack(alignment: .leading, spacing: 10) {
                Text("Point your phone's camera here. Tailscale has to be on.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                Button(model.copied == "link" ? "Copied" : "Copy link") { model.copyLink() }.buttonStyle(Pill()).help(link)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct QRCode: View {
    let link: String, size: CGFloat, label: String
    var body: some View {
        if let i = image { Image(nsImage: i).interpolation(.none).resizable().frame(width: size, height: size)
            .padding(6).background(.white, in: RoundedRectangle(cornerRadius: 8)).accessibilityLabel(label) }
    }
    private var image: NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(link.utf8)
        guard let out = f.outputImage, let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: out.extent.size)
    }
}

// ------------------------------------------------------------------ controls
/// Every button gives a little when pressed, unless the person asked for less motion.
private struct Give: ViewModifier {
    let pressed: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content.scaleEffect(pressed && !still ? 0.97 : 1).animation(still ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.16), value: pressed)
    }
}

/// The one thing to do next: solid ink, like the buttons on the website.
struct Solid: ButtonStyle {
    var height: CGFloat = 28
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12.5, weight: .semibold)).lineLimit(1).foregroundStyle(Color.paper)
            .padding(.horizontal, 16).frame(height: height)
            .background(Color.ink.opacity(c.isPressed ? 0.78 : over ? 0.86 : 1), in: Capsule()).contentShape(Capsule())
            .opacity(enabled ? 1 : 0.6).onHover { over = $0 }.modifier(Give(pressed: c.isPressed))
    }
}

/// A pill drawn by hand: the built-in one leaves small spurs at its ends when only its outline is drawn.
private struct Outline: Shape {
    func path(in r: CGRect) -> Path {
        let b = r.insetBy(dx: 0.5, dy: 0.5), radius = b.height / 2
        return Path { p in
            p.addArc(center: CGPoint(x: b.minX + radius, y: b.midY), radius: radius, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
            p.addArc(center: CGPoint(x: b.maxX - radius, y: b.midY), radius: radius, startAngle: .degrees(270), endAngle: .degrees(90), clockwise: false)
            p.closeSubpath()
        }
    }
}

/// Everything else you can press.
struct Pill: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, 10).frame(height: 23)
            .background(Color.ink.opacity(c.isPressed ? 0.12 : over ? 0.06 : 0), in: Capsule())
            .overlay { Outline().stroke(Color.edge, lineWidth: 1) }.contentShape(Capsule())
            .opacity(enabled ? 1 : 0.5).onHover { over = $0 }.modifier(Give(pressed: c.isPressed))
    }
}

struct Tile: ButtonStyle {
    var on: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.foregroundStyle(on ? Color.paper : Color.ink)
            .background(on ? AnyShapeStyle(Color.ink) : AnyShapeStyle(Color.tile.opacity(c.isPressed ? 1 : over ? 0.8 : 0)), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle()).opacity(enabled ? 1 : 0.45).onHover { over = $0 }.modifier(Give(pressed: c.isPressed))
    }
}

/// A spinner that shows on solid ink.
struct Busy: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { ProgressView().controlSize(.mini).environment(\.colorScheme, scheme == .dark ? .light : .dark) }
}

/// A switch that keeps its colour in a menu bar panel, where the standard one turns grey whenever another app is in front.
struct Slide: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration c: Configuration) -> some View {
        Button { c.isOn.toggle() } label: {
            Capsule().fill(c.isOn ? AnyShapeStyle(Color.live) : AnyShapeStyle(Color.edge)).frame(width: 30, height: 17.5)
                .overlay(alignment: c.isOn ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(2) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.5).animation(still ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.2), value: c.isOn)
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}
