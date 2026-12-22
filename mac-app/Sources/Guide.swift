// The setup guide: every step to get this Mac working from a phone, ticked off by itself as each one is done.
import SwiftUI

enum Step: String, CaseIterable, Identifiable {
    case move, tools, setUp, tailscale, share, phone, connect   // until the dashboard opens on the phone
    case extras, permissions, awake                             // for the rest of it, while someone is still at the Mac
    case telegram, lan, claude, claudeToken, voice              // optional
    var id: String { rawValue }
    static let needed: [Step] = [.move, .tools, .setUp, .tailscale, .share, .phone, .connect]
    static let later: [Step] = [.extras, .permissions, .awake]
    static let optional: [Step] = [.telegram, .lan]
    static let plainWords: [Step] = [.claude, .claudeToken, .voice]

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
        case .claudeToken: return "Keep Claude signed in for a year"
        case .voice: return "Voice control"
        case .lan: return "Local network sharing"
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
        case .claude: return s.hasClaude && (s.claudeSignedIn || s.claudeToken)
        case .claudeToken: return s.claudeToken
        case .voice: return s.hasVoice
        case .lan: return s.lan.works
        }
    }

    /// What to do, in order. **Bold** marks names of buttons and menus.
    func how(_ s: Snapshot) -> [String] {
        switch self {
        case .move: return ["Choose **Move it**. The app copies itself to your **Applications** folder and opens again from there.", "Doesn't work? Drag Mac Ctrl to Applications in Finder, then open it there."]
        case .tools: return s.toolsCause != nil ? [s.toolsCause!.text] : ["Choose **Install tools**, then **Install** in the window that appears. No window? Look behind your other windows.", "Wait for it to finish. It's a free download from Apple and can take several minutes."]
        case .setUp: return ["Choose **Set up** and wait about a minute. It needs the internet."]
        case .tailscale: return ["Tailscale is a free, private connection between your own devices.",
                                 "Choose **Install Tailscale**. It downloads, then Apple's Installer opens: click through it and type this Mac's password.",
                                 "Open **Tailscale** from Applications.",
                                 "Say yes when macOS asks to allow its extension and VPN configuration. Blocked? Search for **extensions** in System Settings and allow Tailscale.",
                                 "Sign in or create a free account, for example with Google or Apple. Remember which account you use: your phone needs the same one."]
        case .share: return ["Mac Ctrl does this by itself once Tailscale is connected. Only devices in your own Tailscale network can open it, and they still have to sign in.",
                             "The first time, a Tailscale page may open and ask to turn on HTTPS. Accept it, and Mac Ctrl goes on by itself.",
                             "Nothing happens? Choose **Share with my devices**. No page? Choose **Tailscale DNS page**, then **Enable HTTPS** near the bottom.",
                             "HTTPS puts this Mac's network name in a public list. The dashboard itself stays private."]
        case .phone: return ["Scan this code, or search for **Tailscale** in the App Store or Google Play.", "Open it and allow the VPN configuration.", "Sign in with the **same account** as on this Mac. If this Mac isn't in the list on your phone, the accounts are different."]
        case .permissions: return ["Choose **Allow…** for each one, then switch on **Mac Ctrl** in the window that opens.",
                                   "Not in the list? Choose **+** and pick Mac Ctrl from Applications.",
                                   "Switched on but still listed here? Choose **It's on already**, which shows up after a moment. It clears the old switch and asks again.",
                                   "For Accessibility, macOS may call it **System & App Protection Override** and offer **Choose Apps**. That's the safer choice: you can then click and type only in those apps.",
                                   "For Full Disk Access, macOS may offer **Choose Folders**. That's the safer choice: pick the folders you need, come back and choose **I chose folders**.",
                                   "To add an app later, choose **Change…** here, then the **info button (i)** next to Mac Ctrl.",
                                   "Then choose **Restart services**, if it shows up here."]
        case .awake: return ["A sleeping Mac can't be reached. Choose **Keep it awake**.", "It works while the Mac is plugged in. On a MacBook, also leave the lid open."]
        case .connect: return [s.net.dashboardLink == nil && s.lan.works ? "Connect your phone to the same Wi-Fi as this Mac." : "Make sure Tailscale is on, on your phone.", "Point your phone's camera at the code below and open the link.", "Choose **Get a sign-in code** and type the 6 characters on your phone. This step then gets its tick by itself.",
                               "In Safari, choose Share, then **Add to Home Screen**, to keep it like an app. You sign in once more inside it, with a new code.",
                               "Page doesn't load? Check that Tailscale is on, on both the phone and this Mac. On the phone, turn off **AdGuard** and other ad blockers, VPNs or DNS apps: they can hide this Mac's address."]
        case .extras: return s.hasBrew
            ? ["Two small free tools let you click the screen and use the terminal from your phone.", "Choose **Install the tools** and wait a few minutes."]
            : ["Two small free tools let you click the screen and use the terminal from your phone. They come from **Homebrew**, so that goes first.",
               "Choose **Install Homebrew**. It's a large download, so give it a few minutes. Then Apple's Installer opens: click through it and type this Mac's password.",
               "When it's done, a button to install the tools shows up here."]
        case .telegram: return ["**Works without Claude.** Get screenshots and files, run commands and click from a chat, even without Tailscale. You make your own private bot, for free.",
                                "No Telegram yet? Get the free app on your phone and sign up with your phone number. Then get it on this Mac too, from **telegram.org**, so you can copy and paste.",
                                "Choose **Open BotFather**, Telegram's own tool for making bots. Press **Start**, then send **/newbot**.",
                                "Answer its two questions: any name, then a user name that nobody uses yet and that ends in **bot**.",
                                "It answers with a token: numbers, a colon, then many letters, like **123456789:AAH…** Copy all of it, paste it here and choose **Next**. Keep it secret.",
                                "Then press **Start** in your new bot. Your Telegram ID is filled in for you.",
                                "Lost the token? Send BotFather **/mybots**, choose your bot, then **API Token**."]
        case .claude: return ["Only for asking in your own words: you tell your Telegram bot what you want, and Claude does it. Everything else works without it. This needs the Telegram bot and a paid Claude plan.",
                              s.hasClaude ? "Choose **Sign in to Claude**. A window opens, then your browser. Sign in with the account that has the paid plan. You don't type anything in the window." : "Choose **Install Claude Code** and wait a minute or two. Then you can sign in here."]
        case .claudeToken: return ["A normal Claude sign-in ends after a while, and you'd need this Mac to sign in again. A token lasts a year. Making one changes nothing else.",
                                   "Choose **Get a token**. A window opens, then your browser. Sign in with the account that has the paid plan, and approve.",
                                   "Go back to the window. The token is the long line that starts with **sk-ant-oat**. Copy all of it. It's shown only once.",
                                   "Paste it here and choose **Save**. The bot restarts by itself. Then close the window, and send your bot a message to try it.",
                                   "Keep it secret: anyone who has it can use your Claude plan."]
        case .lan: return ["Opens the dashboard on your own Wi-Fi, without Tailscale. It works only at home: your phone has to be on the same network as this Mac.",
                            "**Anyone on this Wi-Fi can reach the sign-in page while this is on.** Use it only on a network you trust, never in a hostel, office, school or café.",
                            "It works only on the network where you turn it on. Five wrong tries lock a device out for 15 minutes.",
                            "Your phone will say **This Connection Is Not Private**, because this Mac makes the certificate itself. In Safari, choose **Show Details**, then **visit this website**, then **Visit Website**. In Chrome, choose **Advanced**, then **Proceed**."]
        case .voice: return ["Say what you want instead of typing. Send your bot a voice message, or open **Screen** in the dashboard and tap the microphone next to **Talk to the agent**. This needs the Telegram bot and Claude above.",
                             "This adds **Whisper**, a free program that turns speech into text. Without it, macOS 26 or newer listens itself, and an older macOS can't listen at all.",
                             s.hasBrew ? "Choose **Install Whisper**. It comes from Homebrew, then its speech model is downloaded (574 MB)." : "It comes from **Homebrew**, so choose **Install Homebrew** first. Apple's Installer opens: click through it and type this Mac's password.",
                             "The listening happens on this Mac. The bot shows you what it heard. What you said goes to Claude as text. Voice messages also pass through Telegram."]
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
        .font(.system(size: 12)).foregroundStyle(Color.ink)
        .frame(width: Guide.width)
        .background(Color.paper.ignoresSafeArea())
    }

    @ViewBuilder private func content(_ s: Snapshot) -> some View {
        let needed = Step.needed.filter { !(s.lan.works && s.net.state != .on && [.tailscale, .share, .phone].contains($0)) }  // not needed on home Wi-Fi
        let left = needed.filter { !$0.done(s, connected: model.phoneConnected) }
        let later = Step.later.filter { !$0.done(s, connected: model.phoneConnected) }
        let open = model.guideStep ?? (left.first ?? later.first)?.rawValue ?? ""
        let total = needed.count
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(!left.isEmpty ? "Set up Mac Ctrl" : later.isEmpty ? "All set" : "Your phone is connected").font(.system(size: 26, weight: .semibold)).tracking(-0.9)
                Text(!left.isEmpty ? "\(total - left.count) of \(total) done. Steps tick themselves off as you finish them."
                     : later.isEmpty ? "You can use this Mac from your phone. The steps stay here if something stops working."
                     : "\(later.count == 1 ? "One more thing" : "\(later.count) more things") to do before you leave. \(later.count == 1 ? "It needs" : "They need") someone at this Mac.")
                    .foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                GeometryReader { g in
                    Capsule().fill(Color.tile).overlay(alignment: .leading) {
                        Capsule().fill(Color.live).frame(width: g.size.width * CGFloat(total - left.count) / CGFloat(total))
                    }
                }
                .frame(height: 4).padding(.top, 4).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 6, leading: 20, bottom: 16, trailing: 20))
            ScrollViewReader { scroll in ScrollView {
                VStack(spacing: 6) {
                    if let p = model.problem { Card { Problem(model: model, text: p) } }
                    if s.dashboardInstalled { Card { Doctor(model: model) } }
                    Card { list(Step.needed, s, open, numbered: true) }
                    Card { SectionTitle("Before you leave this Mac"); note("To see and click the screen, use the terminal and keep the Mac reachable."); list(Step.later, s, open, numbered: false) }
                    Card { SectionTitle("Optional"); list(Step.optional, s, open, numbered: false) }
                    Card { SectionTitle("Ask in plain words"); note("Optional. Needs the Telegram bot and a paid Claude plan."); list(Step.plainWords, s, open, numbered: false) }
                    Card { Asked() }
                    Card { Travel(model: model, snap: s) }
                }
                .padding(EdgeInsets(top: 0, leading: 8, bottom: 8, trailing: 8))
            }
            .onAppear { DispatchQueue.main.async { scroll.scrollTo(open) } }
            .onChange(of: open) { _, now in DispatchQueue.main.async { withAnimation { scroll.scrollTo(now) } } }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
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

/// For when something that was set up stopped working.
struct Doctor: View {
    @ObservedObject var model: Model
    var body: some View {
        let fixing = model.busy.contains("repair")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(fixing ? "Checking and fixing" : model.need?.title ?? "Something not working?").fontWeight(.semibold)
                    Text(fixing ? model.step : model.need?.detail ?? model.fixAnswer ?? "Checks what is set up and repairs what it can.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if fixing { ProgressView().controlSize(.small) }
                else { Button(model.need?.button ?? "Check and fix") { model.fix(model.need?.fix ?? .repair) }.buttonStyle(Pill()).disabled(!model.busy.isEmpty) }
            }
            if (model.need != nil || model.problem != nil) && !fixing {
                Button(model.copied == "report" ? "Copied. It has no names or addresses." : "Copy a report to ask for help") { model.copyReport() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.soft)
            }
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 12))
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
                        Circle().fill(done ? AnyShapeStyle(Color.live) : AnyShapeStyle(open ? Color.ink : Color.tile))
                        if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                        else if let number { Text(String(number)).font(.system(size: 11, weight: .semibold)) }
                        else { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                    }
                    .foregroundStyle(done ? .white : open ? Color.paper : Color.ink).frame(width: 22, height: 22)
                    Text(step.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(done && !open ? Color.soft : Color.ink)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.soft).rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(Color.ink.opacity(over ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { over = $0 }.padding(.horizontal, 4)
            .accessibilityLabel("\(step.title), \(done ? "done" : "not done")").accessibilityHint(open ? "Hides the instructions" : "Shows the instructions")
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(step.how(snap).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle().fill(Color.edge).frame(width: 4, height: 4).offset(y: -3).accessibilityHidden(true)
                            Text(LocalizedStringKey(line)).foregroundStyle(Color.ink.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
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
        case .tools: if !done { main(snap.toolsCause == .licence ? "Open Xcode" : "Install tools", .installTools) }
        case .setUp: if !done { main("Set up", .setUp, ready: snap.inApplications && snap.hasTools, wait: "Finish the steps above first.") }
        case .tailscale:
            HStack(spacing: 8) {
                if !done { main(snap.net.state == .missing ? "Install Tailscale" : "Fix it", snap.net.state == .missing ? .getTailscale : .repair) }
                RecheckButton(model: model)
                if done { Text("Connected").foregroundStyle(Color.soft) }
            }
            if !done && snap.net.state != .missing { Text(model.step.isEmpty ? (model.need?.title ?? snap.net.trouble.0) + ". " + (model.need?.detail ?? snap.net.trouble.1) : model.step).foregroundStyle(Color.fault).fixedSize(horizontal: false, vertical: true) }
        case .share:
            if !done {
                main("Share with my devices", .share, ready: snap.dashboardOn && snap.net.state == .on, wait: "Finish the steps above first.")
                Button("Tailscale DNS page") { model.open("https://login.tailscale.com/admin/dns") }.buttonStyle(Pill())
                if !model.step.isEmpty || model.need != nil { Text(model.step.isEmpty ? model.need!.title + ". " + model.need!.detail : model.step).foregroundStyle(Color.fault).fixedSize(horizontal: false, vertical: true) }
            }
        case .phone: QRCode(link: "https://tailscale.com/download", size: 90, label: "Code for the Tailscale download page")
        case .permissions:
            ForEach(Permission.allCases) { p in
                HStack(spacing: 8) {
                    let on = !snap.missing.contains(p)
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.live : Color.soft).accessibilityLabel(on ? "Allowed" : "Not allowed")
                    VStack(alignment: .leading, spacing: 0) { Text(p.title).fontWeight(.medium); Text(p == .accessibility && on && !snap.apps.isEmpty ? "Chosen apps: " + Control.names(snap.apps) : p == .disk && on && !snap.folders.isEmpty ? "Chosen folders: " + Folders.names(snap.folders) : p.use).font(.system(size: 11)).foregroundStyle(Color.soft) }
                    Spacer()
                    if !on { AllowButtons(model: model, permission: p) }
                    else if p == .accessibility && !snap.apps.isEmpty { Button("Change…") { p.openSettings() }.buttonStyle(Pill()) }
                    else if p == .disk && !snap.folders.isEmpty { Button("Check again") { model.useChosenFolders() }.buttonStyle(Pill()).disabled(model.busy.contains("folders")) }
                }
            }
            if snap.restartNeeded { main("Restart services", .restart) }
        case .awake: if !done { main("Keep it awake", .keepAwake) }
        case .connect:
            if let l = snap.net.dashboardLink ?? snap.lan.link {
                HStack(spacing: 14) {
                    QRCode(link: l, size: 90, label: "Code for the dashboard link")
                    SignInCode(model: model, snap: snap)
                }
                if !done { GuideButton(title: "It works on my phone", working: false) { model.phoneConnected = true; model.guideStep = nil } }
            } else { Text("Finish the steps above first.").foregroundStyle(Color.fault) }
        case .extras:
            if !done { GuideButton(title: snap.hasBrew ? "Install the tools" : "Install Homebrew", working: !model.busy.isEmpty) { if snap.hasBrew { model.installTools() } else { model.install(.homebrew) } } }
        case .telegram:
            if done && !model.botAgain {
                Text("Your bot is set up. Send it **/help** in Telegram. To change its starting folder, pictures or Claude model, open the dashboard, then **Services**, then the Telegram agent's **Settings**.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                Button("Connect it again") { model.botAgain = true }.buttonStyle(Pill())
            }
            else if snap.dashboardInstalled { TelegramForm(model: model) }
            else { Text("Finish step 3 first.").foregroundStyle(Color.fault) }
        case .claude:
            if !snap.hasClaude { GuideButton(title: "Install Claude Code", working: !model.busy.isEmpty) { model.installClaude() } }
            else if !snap.claudeSignedIn && !snap.claudeToken { GuideButton(title: "Sign in to Claude", working: false) { model.signInToClaude() } }
        case .claudeToken:
            if snap.telegramInstalled && snap.hasClaude { ClaudeTokenForm(model: model, saved: snap.claudeToken) }
            else { Text("Set up the Telegram bot and Claude above first.").foregroundStyle(Color.fault) }
        case .lan: LanStep(model: model, snap: snap)
        case .voice:
            if !done {
                GuideButton(title: snap.hasBrew ? "Install Whisper" : "Install Homebrew", working: !model.busy.isEmpty) { if snap.hasBrew { model.installVoice() } else { model.install(.homebrew) } }
                if model.busy.contains("voice") { TimelineView(.periodic(from: .now, by: 1)) { _ in Text(Voice.progress).font(.system(size: 11)).foregroundStyle(Color.soft).monospacedDigit() } }
            } else if !snap.telegramInstalled || !snap.hasClaude { Text("Whisper is ready. Set up the Telegram bot and Claude above to use it.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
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
            HStack(spacing: 6) { if working { Busy() }; Text(working ? "Working…" : title) }
        }
        .buttonStyle(Solid()).disabled(working)
    }
}

/// Everything a person has to type or paste at some point, and where it comes from.
struct Asked: View {
    private let items = [("This Mac's password", "Only in windows from Apple or macOS. The steps here never ask for it."),
                         ("Your Tailscale account", "Free. You make it in step 4 and use the same one on your phone in step 6."),
                         ("A sign-in code", "6 characters, for the dashboard. From step 7, from **Sign-in code** in the menu bar panel, or by sending **/mac** to your bot. Works once, for 5 minutes."),
                         ("A bot token", "Optional. From **BotFather** in Telegram."),
                         ("A Claude account", "Optional, only to ask in plain words. Needs a paid plan. The one-year token comes from **Get a token**."),
                         ("The login token", "A spare way into the dashboard when you can't get a code. In the menu bar panel, choose the gear, then **Copy login token**. Keep it in your password manager, above all if you don't use the bot.")]
    var body: some View {
        SectionTitle("What you'll be asked for")
        VStack(alignment: .leading, spacing: 9) {
            ForEach(items, id: \.0) { name, from in
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).fontWeight(.semibold)
                    Text(LocalizedStringKey(from)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 2, leading: 14, bottom: 12, trailing: 14))
    }
}

struct Travel: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    private let tips = ["Restart the Mac once and log in. Check that the top of Mac Ctrl says it's ready.",
                        "After any restart or power cut, someone has to type the Mac's password before you can reach it.",
                        "Tailscale signs devices out after some months. On its **Machines** page, open the menu next to this Mac and choose **Disable key expiry**.",
                        "Open the dashboard on your phone with Wi-Fi off, to be sure it works from outside."]
    var body: some View {
        SectionTitle("Before you travel")
        VStack(alignment: .leading, spacing: 7) {
            ForEach(tips, id: \.self) { t in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle().fill(Color.edge).frame(width: 4, height: 4).offset(y: -3).accessibilityHidden(true)
                    Text(LocalizedStringKey(t)).foregroundStyle(Color.ink.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if snap.dashboardInstalled {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle().fill(Color.edge).frame(width: 4, height: 4).offset(y: -3).accessibilityHidden(true)
                    Text("No Telegram bot? In the menu bar panel, choose the gear, then **Copy login token**, and save it in your password manager. Away from this Mac, it's your only way to sign in again.").foregroundStyle(Color.ink.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(EdgeInsets(top: 2, leading: 14, bottom: 12, trailing: 14))
    }
}
