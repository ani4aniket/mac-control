// The setup work the app does for people, so nobody needs Terminal: official installers, tools, Telegram and Claude Code.
import AppKit
import SwiftUI

/// Where a command line tool is installed, if it is.
func tool(_ name: String) -> String? {
    #if PREVIEW
    if let t = ProcessInfo.processInfo.environment["MC_TOOLS"] { return FileManager.default.isExecutableFile(atPath: t + "/" + name) ? t + "/" + name : nil }
    #endif
    return ["/opt/homebrew/bin/", "/usr/local/bin/", home + "/.local/bin/"].map { $0 + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
}

#if PREVIEW
let servicesFolder = ProcessInfo.processInfo.environment["MC_SERVICES"] ?? ""
let telegramAPI = ProcessInfo.processInfo.environment["MC_TELEGRAM"] ?? "https://api.telegram.org"
#else
let servicesFolder = (Bundle.main.resourceURL?.path ?? "") + "/services"
let telegramAPI = "https://api.telegram.org"
#endif

enum Package: String {
    case tailscale = "https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg"
    case homebrew = "https://github.com/Homebrew/brew/releases/latest/download/Homebrew.pkg"
    var name: String { self == .tailscale ? "Tailscale" : "Homebrew" }

    /// Downloads the maker's own installer. Returns the file, or what went wrong.
    func download() -> (URL?, String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name + ".pkg")
        if let full = noRoom(1000) { return (nil, full) }
        guard isAdmin else { return (nil, "\(name) can only be installed by an administrator of this Mac. " + Cause.notAdmin.text) }
        let (rc, out) = sh("/usr/bin/curl", ["-fsSL", "--retry", "3", "--proto", "=https", "--proto-redir", "=https", "-o", file.path, rawValue], timeout: 1800)
        guard rc == 0 else { return (nil, "\(name) couldn't be downloaded. " + (Cause.of(out) ?? .offline).text) }
        guard Package.isTrusted(file) else {
            try? FileManager.default.removeItem(at: folder)
            return (nil, "The \(name) download didn't pass Apple's check, so it wasn't opened. Try again later.")
        }
        return (file, "")
    }
    /// Signed by a known developer and checked by Apple, the same test macOS uses for downloads.
    static func isTrusted(_ file: URL) -> Bool {
        sh("/usr/sbin/pkgutil", ["--check-signature", file.path]).0 == 0 && sh("/usr/sbin/spctl", ["-a", "-t", "install", file.path], timeout: 60).0 == 0
    }
}

/// Whether Claude Code is signed in. Asking takes a moment, so it is only asked while the guide is open, and a yes is kept.
enum ClaudeSignIn {
    static var guideOpen = false
    private static let lock = NSLock()
    private static var yes = false, asked = Date.distantPast
    static func read() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !yes, guideOpen, Date().timeIntervalSince(asked) > 8, let claude = tool("claude") else { return yes }
        asked = Date()
        let out = sh(claude, ["auth", "status"], timeout: 10).1
        if let a = out.firstIndex(of: "{"), let j = try? JSONSerialization.jsonObject(with: Data(out[a...].utf8)) as? [String: Any] { yes = j["loggedIn"] as? Bool == true }
        return yes
    }
}

/// The bot's own settings file. Only this account can read it.
enum BotSettings {
    static let folder = home + "/.tg-agent", file = folder + "/.env"
    static func has(_ key: String) -> Bool {
        ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            .contains { $0.hasPrefix(key + "=") && !$0.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces).isEmpty }
    }
    /// Empty if it isn't there.
    static func value(_ key: String) -> String {
        ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").components(separatedBy: "\n").first { $0.hasPrefix(key + "=") }
            .map { $0.dropFirst(key.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) } ?? ""
    }
    /// Changes these values and leaves every other line as it is.
    static func save(_ values: [(String, String)]) -> Bool {
        let fm = FileManager.default
        var base = try? String(contentsOfFile: file, encoding: .utf8)
        if base == nil && fm.fileExists(atPath: file) { return false }  // never replace settings that can't be read
        base = base ?? (try? String(contentsOfFile: servicesFolder + "/telegram-agent/.env.example", encoding: .utf8))
        var lines = (base ?? "").components(separatedBy: "\n")
        for (key, value) in values {
            if let i = lines.firstIndex(where: { $0.hasPrefix(key + "=") }) { lines[i] = key + "=" + value } else { lines.append(key + "=" + value) }
        }
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = file + ".new"
        return fm.createFile(atPath: tmp, contents: Data(lines.joined(separator: "\n").utf8), attributes: [.posixPermissions: 0o600]) && rename(tmp, file) == 0
    }
}

/// What the Telegram form knows so far.
struct BotSetup: Equatable {
    var token = ""
    var bot = ""                // its user name, once the token works
    var person: Person?         // who wrote to it
    var ignored: Set<Int> = []
    var trouble = ""            // why no message arrives
    struct Person: Equatable { var id: Int; var name: String }
}

extension Model {
    func install(_ p: Package) {
        perform("install", keep: true) {
            let (file, failure) = p.download()
            guard let file else { return failure }
            DispatchQueue.main.async { NSWorkspace.shared.open(file) }  // Apple's Installer takes over
            return nil
        }
    }

    /// Apple's own window takes over. If the tools are there but broken, that window refuses, and Software Update has the fix.
    func installAppleTools() {
        need = nil
        if snap?.toolsCause == .licence, let xcode = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") { NSWorkspace.shared.open(xcode); return }
        perform("fix") {
            let out = sh("/usr/bin/xcode-select", ["--install"]).1
            guard out.contains("already installed") else { return nil }
            DispatchQueue.main.async { self.open("x-apple.systempreferences:com.apple.Software-Update-Settings.extension") }
            return "Apple's tools are here but don't work. Install what Software Update offers, including Command Line Tools. Nothing there? Restart this Mac and try again."
        }
    }

    /// For a switch that is on but does nothing: forgets the old answer, then asks again. Never clears one that works.
    func startOver(_ p: Permission) {
        asked[p] = nil
        perform("permission", keep: true) {
            guard Permission.missing().contains(p) else { return nil }
            sh("/usr/bin/tccutil", ["reset", p.service, Bundle.main.bundleIdentifier ?? ""])
            DispatchQueue.main.async { self.allow(p) }
            return nil
        }
    }
    func allow(_ p: Permission) { asked[p] = Date(); Permission.remember(inGuide: ClaudeSignIn.guideOpen); p.request() }

    func installTools() {
        perform("install", logs: logsFolder, keep: true) {
            brewInstall(["tmux", "cliclick"], have: { tool("tmux") != nil && tool("cliclick") != nil }, log: "tools.log", what: "The tools couldn't be installed.")
        }
    }

    func installClaude() {
        perform("install", logs: logsFolder, keep: true) {
            if let full = noRoom(1000) { return full }
            var out = ""
            for _ in 0..<2 {
                out = sh("/bin/bash", ["-c", "set -o pipefail; curl -fsSL --retry 3 https://claude.ai/install.sh | bash"], timeout: 1200).1
                if tool("claude") != nil { return nil }
            }
            return explain("Claude Code couldn't be installed.", out, log: "claude.log")
        }
    }

    func installVoice() {
        perform("voice", logs: logsFolder, keep: true) {
            brewInstall(["whisper-cpp"], have: { tool("whisper-cli") != nil }, log: "voice.log", what: "Whisper couldn't be installed.") ?? noRoom(700) ?? Voice.download()
        }
    }

    /// Signing in needs a terminal window, so open one that already runs it.
    func signInToClaude() {
        runClaude("auth login", window: "Sign in to Claude", first: "Your browser opens so you can sign in to Claude.", last: "You can close this window.")
    }
    /// The window is made wide, so the token stays on one line.
    func getClaudeToken() {
        runClaude("setup-token", window: "Get a Claude token", first: "Your browser opens. Approve there, then come back here for the token.",
                  last: "Copy the whole token above and paste it in the Setup guide. It is shown only once.")
    }
    private func runClaude(_ command: String, window: String, first: String, last: String) {
        guard let claude = tool("claude") else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(window + ".command")
        let script = "#!/bin/zsh\nprintf '\\e[8;32;170t'\nclear\necho '\(first)'\necho\n'\(claude)' \(command)\necho\necho '\(last)'\n"
        guard FileManager.default.createFile(atPath: file.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else { return }
        NSWorkspace.shared.open(file)
    }

    /// Gives the bot its own sign-in to Claude, good for a year. A copied token may have picked up line breaks, so those go.
    func saveClaudeToken() {
        let token = claudeToken.components(separatedBy: .whitespacesAndNewlines).joined()
        guard token.range(of: #"^sk-ant-oat\d+-[A-Za-z0-9_-]{40,}$"#, options: .regularExpression) != nil else {
            problem = "That doesn't look like a Claude token. It starts with sk-ant-oat. Copy all of it from the Terminal window."
            return
        }
        perform("claudeToken", logs: Service.telegram.logs, keep: true) {
            guard BotSettings.save([("CLAUDE_CODE_OAUTH_TOKEN", token)]) else { return "The token couldn't be saved." }
            DispatchQueue.main.async { self.claudeToken = "" }
            guard Service.telegram.loaded else { return nil }  // turned off: it reads the token when it starts
            Service.telegram.stop()
            return Service.telegram.start() ? nil : "The token is saved, but the bot didn't start again. Its log says why."
        }
    }

    /// Copies the app to Applications and opens that copy.
    func moveToApplications() {
        let dest = URL(fileURLWithPath: "/Applications/Mac Ctrl.app")
        perform("fix") {
            let fm = FileManager.default
            let new = dest.deletingLastPathComponent().appendingPathComponent(".Mac Ctrl new.app")
            do {  // the old one goes only when the new one is complete
                try? fm.removeItem(at: new)
                try fm.copyItem(at: Bundle.main.bundleURL, to: new)
                if fm.fileExists(atPath: dest.path) { try fm.trashItem(at: dest, resultingItemURL: nil) }
                try fm.moveItem(at: new, to: dest)
            } catch {
                try? fm.removeItem(at: new)
                return isAdmin ? "macOS didn't allow that. Drag Mac Ctrl to Applications in Finder instead." : "Only an administrator can put apps in Applications. " + Cause.notAdmin.text
            }
            DispatchQueue.main.async {
                let opener = Process()
                opener.executableURL = URL(fileURLWithPath: "/bin/sh")
                opener.arguments = ["-c", "sleep 1; open '\(dest.path)'"]
                try? opener.run()
                Permission.forgetAsking()
                NSApp.terminate(nil)
            }
            return nil
        }
    }

    // ---- Telegram
    func checkBot() {
        let token = botSetup.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.range(of: #"^\d{5,}:[A-Za-z0-9_-]{30,}$"#, options: .regularExpression) != nil else {
            problem = "That doesn't look like a bot token. Copy the whole line BotFather sent, with the numbers and the colon."
            return
        }
        problem = nil
        Task {
            busy.insert("bot"); defer { busy.remove("bot") }
            if botAgain { await Task.detached { pauseBot() }.value }  // or it would take the message this waits for
            let (me, failure) = await askTelegram(token, "getMe")
            guard let name = (me as? [String: Any])?["username"] as? String else { problem = failure; return }
            botSetup = BotSetup(token: token, bot: name)
            waitForPerson()
        }
    }

    /// Finds the person's Telegram ID from the first message they send to their new bot.
    func waitForPerson() {
        botWait?.cancel()
        botWait = Task {
            while !Task.isCancelled && botSetup.person == nil {
                let (found, failure) = await askTelegram(botSetup.token, "getUpdates")
                if Task.isCancelled { return }
                if botSetup.trouble != failure { botSetup.trouble = failure }
                let people = (found as? [[String: Any]] ?? []).compactMap { u -> BotSetup.Person? in
                    guard let m = u["message"] as? [String: Any], (m["chat"] as? [String: Any])?["type"] as? String == "private",
                          let f = m["from"] as? [String: Any], let id = f["id"] as? Int, f["is_bot"] as? Bool != true, !botSetup.ignored.contains(id) else { return nil }
                    let name = [f["first_name"], f["last_name"]].compactMap { $0 as? String }.joined(separator: " ")
                    return .init(id: id, name: name + ((f["username"] as? String).map { " (@\($0))" } ?? ""))
                }
                if !Task.isCancelled, let p = people.last { botSetup.person = p; return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
    func notMe() {
        if let p = botSetup.person { botSetup.ignored.insert(p.id) }
        botSetup.person = nil
        waitForPerson()
    }
    func forgetBot() {
        botWait?.cancel(); botSetup = BotSetup()
        botAgain = false
        Task.detached { resumeBot() }
    }

    func finishBot() {
        guard let p = botSetup.person else { return }
        let token = botSetup.token
        perform("telegram", logs: logsFolder, keep: true) {
            guard BotSettings.save([("TELEGRAM_BOT_TOKEN", token), ("TELEGRAM_OWNER_ID", String(p.id))]) else { return "The bot's settings couldn't be saved." }
            if let full = noRoom(500) { return full }
            if let failure = Service.telegram.reinstall() { return failure }
            #if !PREVIEW
            usleep(3_000_000)
            guard Service.telegram.running else { return "The bot didn't start. " + (Service.telegram.complaint?.text ?? "Try again. If it keeps happening, its log says why.") }
            #endif
            DispatchQueue.main.async {
                self.botAgain = false
                self.forgetBot()
                Task { _ = await self.askTelegram(token, "sendMessage", ["chat_id": String(p.id), "text": "Mac Ctrl is connected to this chat. Send /help to see what you can do."]) }
            }
            return nil
        }
    }

    /// The answer, or what to tell the person. Never shows the address, because the token is part of it.
    func askTelegram(_ token: String, _ method: String, _ values: [String: String] = [:]) async -> (Any?, String) {
        guard var c = URLComponents(string: "\(telegramAPI)/bot\(token)/\(method)") else { return (nil, "That token doesn't work.") }
        if !values.isEmpty { c.queryItems = values.map { URLQueryItem(name: $0, value: $1) } }
        guard let url = c.url, let (d, _) = try? await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return (nil, "Couldn't reach Telegram. Check the internet connection and try again.") }
        if j["ok"] as? Bool == true { return (j["result"], "") }
        if j["error_code"] as? Int == 409 { return (nil, Cause.botElsewhere.text) }
        return (nil, j["error_code"] as? Int == 429 ? "Telegram asks to wait a moment. This goes on by itself." : "Telegram doesn't know that token. Copy it again from BotFather.")
    }
}

/// Saves what a command printed, without any line that mentions a token.
func writeLog(_ text: String, _ name: String) {
    try? FileManager.default.createDirectory(atPath: logsFolder, withIntermediateDirectories: true)
    try? text.split(separator: "\n").filter { !$0.lowercased().contains("token") }.joined(separator: "\n").write(toFile: logsFolder + "/" + name, atomically: true, encoding: .utf8)
}

struct ClaudeTokenForm: View {
    @ObservedObject var model: Model
    let saved: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Get a token") { model.getClaudeToken() }.buttonStyle(Pill())
            SecureField(saved ? "Paste a new token here" : "Paste the token here", text: $model.claudeToken).textFieldStyle(.roundedBorder).onSubmit { model.saveClaudeToken() }
            GuideButton(title: saved ? "Replace it" : "Save", working: model.busy.contains("claudeToken")) { model.saveClaudeToken() }
            if saved { Text("The bot has a token. Set a reminder to replace it within a year.").font(.system(size: 11)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct TelegramForm: View {
    @ObservedObject var model: Model
    var body: some View {
        let b = model.botSetup
        VStack(alignment: .leading, spacing: 8) {
            if b.bot.isEmpty {
                Button("Open BotFather") { model.open("https://t.me/BotFather") }.buttonStyle(Pill())
                SecureField("Paste the token here", text: $model.botSetup.token).textFieldStyle(.roundedBorder).onSubmit { model.checkBot() }
                GuideButton(title: "Next", working: model.busy.contains("bot")) { model.checkBot() }
            } else if let p = b.person {
                Text("Is this you?").foregroundStyle(Color.soft)
                Text(p.name).font(.system(size: 14, weight: .semibold))
                Text("This account will be able to control this Mac.").font(.system(size: 11)).foregroundStyle(Color.soft)
                HStack {
                    GuideButton(title: "Yes, connect it", working: model.busy.contains("telegram")) { model.finishBot() }
                    if !model.busy.contains("telegram") { Button("Not me") { model.notMe() }.buttonStyle(Pill()) }
                }
            } else {
                HStack(spacing: 14) {
                    QRCode(link: "https://t.me/\(b.bot)", size: 80, label: "Code for your bot")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Found **@\(b.bot)**. Scan the code or open your bot, then press **Start**.").fixedSize(horizontal: false, vertical: true)
                        Button("Open my bot") { model.open("https://t.me/\(b.bot)") }.buttonStyle(Pill())
                    }
                }
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Waiting for your message…").foregroundStyle(Color.soft) }
                if !b.trouble.isEmpty { Text(b.trouble).foregroundStyle(Color.fault).fixedSize(horizontal: false, vertical: true) }
                Button("Use another token") { model.forgetBot() }.buttonStyle(Pill())
            }
        }
    }
}
