// The panel under the menu bar icon: a status card with the one thing to do next, then a row for each service
// and shared web app, then quick actions.
import CoreImage.CIFilterBuiltins
import SwiftUI

extension Color {
    init(hex v: UInt32) { self.init(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }
    static let fault = Color(hex: 0xF5B04C)
    static let on = Color(hex: 0x8B6CF6)
    static let edge = Color.white.opacity(0.13)
    static let card = Color(hex: 0x15101F).opacity(0.58)
}

/// Two colors, from the top left corner to the bottom right one.
struct Duo {
    let a: UInt32, b: UInt32
    init(_ a: UInt32, _ b: UInt32) { (self.a, self.b) = (a, b) }
    var gradient: LinearGradient { LinearGradient(colors: [Color(hex: a), Color(hex: b)], startPoint: .topLeading, endPoint: .bottomTrailing) }
    static let good = Duo(0x6C4DF2, 0xB53AC4), fault = Duo(0xC2610C, 0xA8323A), off = Duo(0x5B5670, 0x46415A)
}

/// The purple behind everything. It is fully solid: nothing behind the window shows through.
struct Backdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x2F2B45), Color(hex: 0x33285C), Color(hex: 0x2D2858)], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(hex: 0x4A3590), .clear], center: .init(x: 0.65, y: 0.02), startRadius: 0, endRadius: 260)
            RadialGradient(colors: [Color(hex: 0x56265A).opacity(0.9), .clear], center: .init(x: 0, y: 0.5), startRadius: 0, endRadius: 280)
            RadialGradient(colors: [Color(hex: 0x3A3A8C).opacity(0.8), .clear], center: .init(x: 1, y: 0.95), startRadius: 0, endRadius: 280)
        }
    }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 10))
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
                    if s.dashboardInstalled && s.inApplications {
                        if !s.missing.isEmpty { Card { Permissions(model: model, missing: s.missing) } }
                        Card {
                            SectionTitle("Services")
                            ForEach(Switch.allCases) { ServiceRow(model: model, item: $0, snap: s) }
                            Color.clear.frame(height: 5)
                        }
                        if !s.net.apps.isEmpty { Card { WebApps(model: model, apps: s.net.apps) } }
                        Card { QuickActions(model: model, snap: s) }
                    }
                }
                .padding(EdgeInsets(top: 0, leading: 6, bottom: 6, trailing: 6))
            } else {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Checking this Mac…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 140)
            }
        }
        .font(.system(size: 12))
        .frame(width: Panel.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(Backdrop())
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.edge, lineWidth: 1) }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(EdgeInsets(top: 9, leading: 12, bottom: 3, trailing: 12)).accessibilityAddTraits(.isHeader)
    }
}

// ------------------------------------------------------------------ top
struct TopBar: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    private var logo: NSImage {
        #if PREVIEW
        NSWorkspace.shared.icon(forFile: "/Applications/Mac Control.app")
        #else
        NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        #endif
    }
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: logo).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
            Text("Mac Control").font(.system(size: 14, weight: .bold))
            Spacer()
            Menu {
                Button("Setup guide") { model.showGuide?(nil) }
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
                Toggle("Open at login", isOn: Binding(get: { model.atLogin }, set: { model.setAtLogin($0) }))
                Button("About Mac Control") { NSApp.activate(ignoringOtherApps: true); NSApp.orderFrontStandardAboutPanel(nil) }
                Divider()
                if snap.inApplications { Button("Uninstall…") { model.askToUninstall() } }
                Button("Quit (services keep running)") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: model.copied == "token" ? "checkmark" : "gearshape").font(.system(size: 13))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary).help("Settings").accessibilityLabel("Settings")
        }
        .padding(EdgeInsets(top: 9, leading: 14, bottom: 8, trailing: 10))
    }
}

struct StatusCard: View {
    @ObservedObject var model: Model
    let reach: Reach

    var body: some View {
        let working = !model.busy.isEmpty && reach.fix != nil
        let colors = reach.ok ? Duo.good : Duo.fault
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: reach.symbol).font(.system(size: 15, weight: .medium)).frame(width: 32, height: 32)
                    .background(colors.gradient, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 1) {
                    Text(reach.title).font(.system(size: 13, weight: .bold))
                    Text(reach.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75))
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            Button { if let f = reach.fix { model.fix(f) } else { model.openDashboard() } } label: {
                HStack(spacing: 6) {
                    if working { ProgressView().controlSize(.small) }
                    Text(working ? "Working…" : reach.button)
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 27)
                .background(colors.gradient, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
            }
            .buttonStyle(Press()).disabled(working).keyboardShortcut(.defaultAction)
        }
        .foregroundStyle(.white)
        .padding(10)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 10))
    }
}

// ------------------------------------------------------------------ rows
/// A picture tile, two lines of text and a control. Every row in the panel is one of these.
struct Row<Icon: View, Control: View>: View {
    let colors: Duo
    var dim = false
    let title: String, note: String
    var warn = false
    @ViewBuilder let icon: Icon
    @ViewBuilder let control: Control
    @State private var over = false

    var body: some View {
        HStack(spacing: 10) {
            icon.foregroundStyle(.white.opacity(dim ? 0.7 : 1)).frame(width: 30, height: 30)
                .background((dim ? Duo.off : colors).gradient, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(note).font(.system(size: 11)).foregroundStyle(warn ? AnyShapeStyle(Color.fault) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            control
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(.white.opacity(over ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 4)
        .onHover { over = $0 }
    }
}

struct ServiceRow: View {
    @ObservedObject var model: Model
    let item: Switch
    let snap: Snapshot

    var body: some View {
        let state = model.state(item, snap), busy = model.busy.contains(item.rawValue) || model.busy.contains("restart") && item != .keepAwake
        let absent = item == .telegram && !snap.telegramInstalled
        let colors = item == .dashboard ? Duo(0x7A5CFF, 0xE23FC8) : item == .telegram ? Duo(0x22B8F0, 0x3A5BF0) : Duo(0xFF9A2E, 0xF0345F)
        Row(colors: colors, dim: state == .off, title: item.title, note: note(state, absent), warn: state == .waiting) {
            Image(systemName: item.symbol).font(.system(size: 14, weight: .medium))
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
    private let colors = [Duo(0xFF4FA3, 0xF0345F), Duo(0x1FD18B, 0x0E8FA8), Duo(0xB45CFF, 0x6C4DF2), Duo(0xFFB52E, 0xE8622A), Duo(0x2EC5F0, 0x2B6FE0)]

    var body: some View {
        SectionTitle("Web apps shared with your devices")
        ForEach(apps.prefix(4)) { a in
            Row(colors: colors[a.port % colors.count], dim: !a.running, title: a.title,
                note: !a.running ? "Not running" : a.name.isEmpty ? "Running" : "Port \(String(a.port))") {
                if a.name.isEmpty { Image(systemName: "globe").font(.system(size: 14, weight: .medium)) }
                else { Text(a.name.prefix(1).uppercased()).font(.system(size: 15, weight: .bold, design: .rounded)) }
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
                    .foregroundStyle(.secondary).accessibilityLabel("More for \(a.title)")
                } else {
                    Button("Stop sharing") { model.stopSharing(a) }.buttonStyle(Pill())
                }
            }
        }
        if apps.count > 4 {
            Text("\(apps.count - 4) more in the dashboard").font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 4)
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
            Row(colors: Duo(0xF59A23, 0xD4502A), title: p.title, note: p.use) {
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
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.fault).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let l = model.problemLogs { Button("Show log") { model.openFolder(l) }.buttonStyle(Pill()) }
            Button { model.problem = nil } label: { Image(systemName: "xmark").font(.system(size: 11)).frame(width: 20, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss").accessibilityLabel("Dismiss")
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
        .padding(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
    }
    private func tile(_ symbol: String, _ name: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(height: 14)
                Text(name).font(.system(size: 10.5, weight: .medium))
            }
            .frame(maxWidth: .infinity).frame(height: 41)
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
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button(model.copied == "code" ? "Copied" : "Copy") { model.copyCode() }.buttonStyle(Pill())
                Button("New code") { model.newCode() }.buttonStyle(Pill())
            }
        }
        .frame(maxWidth: .infinity).padding(9)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct LinkBox: View {
    @ObservedObject var model: Model
    let link: String
    var body: some View {
        HStack(spacing: 14) {
            QRCode(link: link, size: 84, label: "Code for the dashboard link")
            VStack(alignment: .leading, spacing: 10) {
                Text("Point your phone's camera here. Tailscale has to be on.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(model.copied == "link" ? "Copied" : "Copy link") { model.copyLink() }.buttonStyle(Pill()).help(link)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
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
struct Press: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View { c.label.opacity(c.isPressed ? 0.8 : enabled ? 1 : 0.75) }
}

struct Pill: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize().padding(.horizontal, 9).frame(height: 21)
            .background(.white.opacity(c.isPressed ? 0.26 : over ? 0.2 : 0.13), in: Capsule()).contentShape(Capsule())
            .opacity(enabled ? 1 : 0.5).onHover { over = $0 }
    }
}

struct Tile: ButtonStyle {
    var on: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.background(.white.opacity(c.isPressed || on ? 0.17 : over ? 0.11 : 0.06), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle()).opacity(enabled ? 1 : 0.45).onHover { over = $0 }
    }
}

/// A switch that keeps its colour in a menu bar panel, where the standard one turns grey whenever another app is in front.
struct Slide: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration c: Configuration) -> some View {
        Button { c.isOn.toggle() } label: {
            Capsule().fill(c.isOn ? AnyShapeStyle(Color.on) : AnyShapeStyle(Color.white.opacity(0.2))).frame(width: 30, height: 17.5)
                .overlay(alignment: c.isOn ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(2) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.5).animation(still ? nil : .easeOut(duration: 0.15), value: c.isOn)
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}
