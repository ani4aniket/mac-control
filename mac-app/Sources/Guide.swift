// The setup guide: every step to get this Mac working from a phone, ticked off by itself as each one is done.
import SwiftUI

enum Step: String, CaseIterable, Identifiable {
    case move, tools, setUp, extras, tailscale, share, phone, permissions, awake, connect   // needed
    case telegram, claude                                                                   // optional
    var id: String { rawValue }
    static let needed: [Step] = [.move, .tools, .setUp, .extras, .tailscale, .share, .phone, .permissions, .awake, .connect]
    static let optional: [Step] = [.telegram, .claude]

    var title: String {
        switch self {
        case .move: return "Move the app to Applications"
        case .tools: return "Install Apple's command line tools"
        case .setUp: return "Set up the dashboard"
        case .tailscale: return "Connect this Mac to Tailscale"
        case .share: return "Share the dashboard with your phone"
        case .phone: return "Connect your phone to Tailscale"
        case .permissions: return "Allow the permissions"
        case .awake: return "Keep this Mac awake"
        case .connect: return "Open it on your phone"
        case .extras: return "Add the screen and terminal tools"
        case .telegram: return "Telegram bot"
        case .claude: return "Ask in plain words with Claude"
        }
    }

    func done(_ s: Snapshot, connected: Bool) -> Bool {
        switch self {
        case .move: return s.inApplications
        case .tools: return s.hasTools
        case .setUp: return s.dashboardInstalled
        case .tailscale: return s.net.state == .on
        case .share: return s.net.dashboardLink != nil
        case .phone: return s.net.phone != nil
        case .permissions: return s.dashboardInstalled && s.missing.isEmpty && !s.restartNeeded
        case .awake: return s.keepAwakeOn || s.neverSleeps
        case .connect: return connected
        case .extras: return s.hasTmux && s.hasCliclick
        case .telegram: return s.telegramInstalled
        case .claude: return s.hasClaude && s.claudeSignedIn
        }
    }

    /// What to do, in order. **Bold** marks names of buttons and menus.
    func how(_ s: Snapshot) -> [String] {
        switch self {
        case .move: return ["Choose **Move it**. The app copies itself to your **Applications** folder and opens again from there.", "Doesn't work? Drag Mac Control to Applications in Finder, then open it there."]
        case .tools: return ["Choose **Install tools**, then **Install** in the window that appears.", "Wait for it to finish. It's a free download from Apple and can take several minutes."]
        case .setUp: return ["Choose **Set up** and wait about a minute. It needs the internet."]
        case .tailscale: return ["Tailscale is a free, private connection between your own devices.",
                                 "Choose **Install Tailscale**. It downloads, then Apple's Installer opens: click through it and type this Mac's password.",
                                 "Open **Tailscale** from Applications.",
                                 "Say yes when macOS asks to allow its extension and VPN configuration.",
                                 "Sign in, for example with Google or Apple. Remember which account you use."]
        case .share: return ["Choose **Share with my devices**. Only devices on your own Tailscale account can open it.",
                             "The first time, a Tailscale page may open and ask to turn on HTTPS. Accept it, then come back and choose **Share with my devices** again.",
                             "No page? Choose **Tailscale DNS page**, then **Enable HTTPS** near the bottom.",
                             "HTTPS puts this Mac's network name in a public list. The dashboard itself stays private."]
        case .phone: return ["Scan this code, or search for **Tailscale** in the App Store or Google Play.", "Open it and allow the VPN configuration.", "Sign in with the **same account** as on this Mac."]
        case .permissions: return ["Choose **Allow…** for each one, then switch on **Mac Control** in the window that opens.",
                                   "Not in the list? Choose **+** and pick Mac Control from Applications.",
                                   "Switched on but still listed here? Remove it with **–**, then add it again with **+**.",
                                   "For Accessibility, macOS may call it **System & App Protection Override** and offer **Choose Apps**. That's the safer choice: you can then click and type only in those apps.",
                                   "For Full Disk Access, macOS may offer **Choose Folders**. That's the safer choice: pick the folders you need, come back and choose **I chose folders**.",
                                   "Then choose **Restart services**, if it shows up here."]
        case .awake: return ["A sleeping Mac can't be reached. Choose **Keep it awake**.", "It works while the Mac is plugged in."]
        case .connect: return ["Make sure Tailscale is on, on your phone.", "Point your phone's camera at the code below and open the link.", "Choose **Get a sign-in code** and type it on your phone.",
                               "In Safari, choose Share, then **Add to Home Screen**, to keep it like an app."]
        case .extras: return s.hasBrew
            ? ["Two small free tools let you click the screen and use the terminal from your phone.", "Choose **Install the tools** and wait a few minutes."]
            : ["Two small free tools let you click the screen and use the terminal from your phone. They come from **Homebrew**, so that goes first.",
               "Choose **Install Homebrew**. It's a large download, so give it a few minutes. Then Apple's Installer opens: click through it and type this Mac's password.",
               "When it's done, a button to install the tools shows up here."]
        case .telegram: return ["Control this Mac from a chat, even without Tailscale. You make your own private bot, for free.",
                                "Do this on this Mac, so you can copy and paste. Open **BotFather** in Telegram and send **/newbot**.",
                                "Answer its two questions: any name, then a user name that ends in **bot**.",
                                "Copy the long token it sends you, and paste it here. Keep it secret."]
        case .claude: return ["Tell your Telegram bot what you want in your own words, and Claude does it. This needs the Telegram bot and a paid Claude plan.",
                              s.hasClaude ? "Choose **Sign in to Claude**. A window opens, then your browser." : "Choose **Install Claude Code** and wait a minute or two. Then you can sign in here."]
        }
    }
}

struct Guide: View {
    @ObservedObject var model: Model
    static let width: CGFloat = 420

    var body: some View {
        Group {
            if let s = model.snap { content(s) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .font(.system(size: 12))
        .frame(width: Guide.width)
        .background(Backdrop().ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func content(_ s: Snapshot) -> some View {
        let left = Step.needed.filter { !$0.done(s, connected: model.phoneConnected) }
        let open = model.guideStep ?? left.first?.rawValue ?? ""
        let total = Step.needed.count
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(left.isEmpty ? "All set" : "Set up Mac Control").font(.system(size: 17, weight: .bold))
                Text(left.isEmpty ? "You can use this Mac from your phone. The steps stay here if something stops working."
                     : "\(total - left.count) of \(total) done. Steps tick themselves off as you finish them.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                GeometryReader { g in
                    Capsule().fill(.white.opacity(0.12)).overlay(alignment: .leading) {
                        Capsule().fill(Duo.good.gradient).frame(width: g.size.width * CGFloat(total - left.count) / CGFloat(total))
                    }
                }
                .frame(height: 5).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 6, leading: 16, bottom: 12, trailing: 16))
            ScrollViewReader { scroll in ScrollView {
                VStack(spacing: 6) {
                    if let p = model.problem { Card { Problem(model: model, text: p) } }
                    Card { list(Step.needed, s, open, numbered: true) }
                    Card { SectionTitle("Optional"); list(Step.optional, s, open, numbered: false) }
                    Card { Travel() }
                }
                .padding(EdgeInsets(top: 0, leading: 6, bottom: 6, trailing: 6))
            }
            .onAppear { DispatchQueue.main.async { scroll.scrollTo(open) } }
            .onChange(of: open) { _, now in DispatchQueue.main.async { withAnimation { scroll.scrollTo(now) } } }
            }
        }
    }

    private func list(_ steps: [Step], _ s: Snapshot, _ open: String, numbered: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element) { i, step in
                StepRow(model: model, step: step, snap: s, number: numbered ? i + 1 : nil, open: open == step.rawValue).id(step.rawValue)
            }
        }
        .padding(.vertical, 4)
    }
}

struct StepRow: View {
    @ObservedObject var model: Model
    let step: Step, snap: Snapshot
    let number: Int?
    let open: Bool
    @State private var over = false

    var body: some View {
        let done = step.done(snap, connected: model.phoneConnected)
        VStack(alignment: .leading, spacing: 0) {
            Button { model.guideStep = open ? "none" : step.rawValue } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(done ? AnyShapeStyle(Duo.good.gradient) : AnyShapeStyle(Color.white.opacity(open ? 0.22 : 0.12)))
                        if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                        else if let number { Text(String(number)).font(.system(size: 11, weight: .semibold)) }
                        else { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                    }
                    .frame(width: 22, height: 22)
                    Text(step.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(done && !open ? .secondary : .primary)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(.white.opacity(over ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { over = $0 }.padding(.horizontal, 4)
            .accessibilityLabel("\(step.title), \(done ? "done" : "not done")").accessibilityHint(open ? "Hides the instructions" : "Shows the instructions")
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(step.how(snap).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle().fill(.white.opacity(0.4)).frame(width: 4, height: 4).offset(y: -3).accessibilityHidden(true)
                            Text(LocalizedStringKey(line)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    actions(done)
                }
                .padding(EdgeInsets(top: 4, leading: 44, bottom: 12, trailing: 14))
            }
        }
    }

    @ViewBuilder private func actions(_ done: Bool) -> some View {
        switch step {
        case .move: if !done { main("Move it", .moveApp) }
        case .tools: if !done { main("Install tools", .installTools) }
        case .setUp: if !done { main("Set up", .setUp, ready: snap.inApplications && snap.hasTools, wait: "Finish the steps above first.") }
        case .tailscale: if !done { main(snap.net.state == .off ? "Open Tailscale" : "Install Tailscale", snap.net.state == .off ? .openTailscale : .getTailscale) }
        case .share:
            if !done {
                main("Share with my devices", .share, ready: snap.dashboardOn && snap.net.state == .on, wait: "Finish the steps above first.")
                Button("Tailscale DNS page") { model.open("https://login.tailscale.com/admin/dns") }.buttonStyle(Pill())
            }
        case .phone: QRCode(link: "https://tailscale.com/download", size: 90, label: "Code for the Tailscale download page")
        case .permissions:
            ForEach(Permission.allCases) { p in
                HStack(spacing: 8) {
                    let on = !snap.missing.contains(p)
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.on : .secondary).accessibilityLabel(on ? "Allowed" : "Not allowed")
                    VStack(alignment: .leading, spacing: 0) { Text(p.title).fontWeight(.medium); Text(p == .accessibility && on && !snap.apps.isEmpty ? "Chosen apps: " + Control.names(snap.apps) : p == .disk && on && !snap.folders.isEmpty ? "Chosen folders: " + Folders.names(snap.folders) : p.use).font(.system(size: 11)).foregroundStyle(.secondary) }
                    Spacer()
                    if !on { AllowButtons(model: model, permission: p) }
                    else if p == .accessibility && !snap.apps.isEmpty { Button("Change…") { p.openSettings() }.buttonStyle(Pill()) }
                    else if p == .disk && !snap.folders.isEmpty { Button("Check again") { model.useChosenFolders() }.buttonStyle(Pill()).disabled(model.busy.contains("folders")) }
                }
            }
            if snap.restartNeeded { main("Restart services", .restart) }
        case .awake: if !done { main("Keep it awake", .keepAwake) }
        case .connect:
            if let l = snap.net.dashboardLink {
                HStack(spacing: 14) {
                    QRCode(link: l, size: 90, label: "Code for the dashboard link")
                    VStack(alignment: .leading, spacing: 8) {
                        if model.guideCode && !model.code.isEmpty {
                            Text(model.code).font(.system(size: 21, weight: .semibold, design: .monospaced)).tracking(3).textSelection(.enabled)
                                .accessibilityLabel(model.code.map(String.init).joined(separator: " "))
                            Text("Works once, for 5 minutes.").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Button(model.guideCode && !model.code.isEmpty ? "New code" : "Get a sign-in code") { model.guideCode = model.newCode() }.buttonStyle(Pill()).disabled(!snap.dashboardOn)
                    }
                }
                if !done { GuideButton(title: "It works on my phone", working: false) { model.phoneConnected = true; model.guideStep = nil } }
            } else { Text("Finish the steps above first.").foregroundStyle(Color.fault) }
        case .extras:
            if !done { GuideButton(title: snap.hasBrew ? "Install the tools" : "Install Homebrew", working: !model.busy.isEmpty) { if snap.hasBrew { model.installTools() } else { model.install(.homebrew) } } }
        case .telegram:
            if done { Text("Your bot is set up. Send it **/help** in Telegram.").foregroundStyle(.secondary) }
            else if snap.dashboardInstalled { TelegramForm(model: model) }
            else { Text("Finish step 3 first.").foregroundStyle(Color.fault) }
        case .claude:
            if !snap.hasClaude { GuideButton(title: "Install Claude Code", working: !model.busy.isEmpty) { model.installClaude() } }
            else if !snap.claudeSignedIn { GuideButton(title: "Sign in to Claude", working: false) { model.signInToClaude() } }
        }
    }
    @ViewBuilder private func main(_ title: String, _ fix: Fix, ready: Bool = true, wait: String = "") -> some View {
        if ready { GuideButton(title: title, working: !model.busy.isEmpty) { model.fix(fix) } }
        else { Text(wait).foregroundStyle(Color.fault) }
    }
}

struct GuideButton: View {
    let title: String, working: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) { if working { ProgressView().controlSize(.mini) }; Text(working ? "Working…" : title) }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 26)
                .background(Duo.good.gradient, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }
        .buttonStyle(Press()).disabled(working)
    }
}

struct Travel: View {
    private let tips = ["Restart the Mac once and log in. Check that the top of Mac Control says it's ready.",
                        "After any restart or power cut, someone has to type the Mac's password before you can reach it.",
                        "Tailscale signs devices out after some months. On its **Machines** page, open the menu next to this Mac and choose **Disable key expiry**.",
                        "Open the dashboard on your phone with Wi-Fi off, to be sure it works from outside."]
    var body: some View {
        SectionTitle("Before you travel")
        VStack(alignment: .leading, spacing: 7) {
            ForEach(tips, id: \.self) { t in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle().fill(.white.opacity(0.4)).frame(width: 4, height: 4).offset(y: -3).accessibilityHidden(true)
                    Text(LocalizedStringKey(t)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(EdgeInsets(top: 2, leading: 14, bottom: 12, trailing: 14))
    }
}
