// Which AI does what is asked in plain words. Claude unless the person chose another one. The bot reads the choice from
// its settings for every message (telegram-agent/ai.py), so nothing has to be restarted.
import SwiftUI

enum AI: String, CaseIterable, Identifiable {
    case claude, openai, gemini, ollama, other
    var id: String { rawValue }
    var name: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "ChatGPT"
        case .gemini: return "Gemini"
        case .ollama: return "Ollama, on this Mac"
        case .other: return "Another service"
        }
    }
    /// The names ai.py uses.
    var key: String? { self == .openai ? "OPENAI_API_KEY" : self == .gemini ? "GEMINI_API_KEY" : self == .other ? "OTHER_AI_API_KEY" : nil }
    var model: String? { self == .ollama ? "OLLAMA_MODEL" : self == .other ? "OTHER_AI_MODEL" : nil }
    static let address = "OTHER_AI_ADDRESS"

    static var chosen: AI { AI(rawValue: BotSettings.value("AI_PROVIDER").lowercased()) ?? .claude }
    /// Whether everything it needs is filled in. Claude has checks of its own.
    var filledIn: Bool {
        switch self {
        case .claude: return true
        case .openai, .gemini: return BotSettings.has(key!)
        case .ollama: return BotSettings.has(model!)
        case .other: return BotSettings.has(AI.address) && BotSettings.has(model!)
        }
    }
    var about: [String] {
        switch self {
        case .claude: return []
        case .openai: return ["Needs an API key from OpenAI, which is paid by use. **A ChatGPT plan doesn't include it.** You add credit to the same account.",
                              "Choose **Get a key**, sign in, make a new key, copy it and paste it here."]
        case .gemini: return ["Needs an API key from Google. It can be free with limits, and then Google may use what you send to improve its products.",
                              "Choose **Get a key**, sign in, make a key, copy it and paste it here."]
        case .ollama: return ["Free and private: the AI runs on this Mac and nothing goes to an AI company. It needs a Mac with plenty of memory, and it's slower and makes more mistakes than the others.",
                              "Install **Ollama**, open it and download a model there. One that can also see pictures works best. Then choose it here."]
        case .other: return ["For a service or program that works like OpenAI's API, such as OpenRouter or LM Studio. Its help page has the address, which often ends in **/v1**, and the name of the model."]
        }
    }
    /// How the bot stays signed in to it. Claude's own way is in the guide.
    var staying: [String] {
        switch self {
        case .claude: return []
        case .openai, .gemini: return ["\(name) uses your key, so there is no sign-in that ends after a while. The key works until you delete it, it's blocked, or it reaches an end date you gave it.",
                                       self == .openai ? "What can stop it is money: when the credit in your OpenAI account runs out, the bot says so. Look at your credit before a long trip." : "What can stop it is a limit: a free key only allows so much use. The bot tells you when it's reached.",
                                       "To use a new key, paste it in **Choose your AI** above."]
        case .ollama: return ["Ollama has no sign-in, because it runs on this Mac. It only has to be open.", "Let it open by itself after a restart: in **System Settings**, **General**, **Login Items**, check that Ollama is there."]
        case .other: return ["This service uses the key you saved, if it needs one. Its website says whether keys end after a while.", "To use a new key, paste it in **Choose your AI** above."]
        }
    }
    /// Nil if the service accepts what is saved. It asks for the list of models, which costs nothing.
    func trouble() -> String? {
        let saved = key.map(BotSettings.value) ?? ""
        switch self {
        case .claude: return nil
        case .openai, .gemini:
            switch AI.status(base + "/models", key: saved) {
            case 200: return nil
            case 0: return "\(name) can't be reached. Check the internet connection and try again."
            case 400, 401, 403: return "\(name) no longer accepts the saved key. Make a new one and paste it in Choose your AI."
            case let code: return "\(name) couldn't check the key (\(code)). Try again in a minute."
            }
        case .ollama:
            guard let have = AI.ollamaModels() else { return "Ollama isn't running. Open it on this Mac." }
            return have.contains(BotSettings.value(model!)) ? nil : "Ollama no longer has the model you chose. Choose another one in Choose your AI."
        case .other:
            let code = AI.status(BotSettings.value(AI.address) + "/models", key: saved)
            return code == 0 ? "Nothing answers at that service's address." : code == 401 || code == 403 ? "That service no longer accepts the saved key." : nil
        }
    }
    fileprivate var base: String { self == .openai ? "https://api.openai.com/v1" : "https://generativelanguage.googleapis.com/v1beta/openai" }
    var page: (String, String)? {
        switch self {
        case .openai: return ("Get a key", "https://platform.openai.com/api-keys")
        case .gemini: return ("Get a key", "https://aistudio.google.com/apikey")
        case .ollama: return ("Get Ollama", "https://ollama.com/download")
        default: return nil
        }
    }
}

/// What is being filled in.
struct AIForm: Equatable {
    var pick: AI?
    var key = "", address = "", model = ""
    var models: [String]?   // in Ollama. Nil: it didn't answer
    var looked = false
    static func saved(_ ai: AI) -> AIForm {
        AIForm(pick: ai, address: ai == .other ? BotSettings.value(AI.address) : "", model: ai.model.map(BotSettings.value) ?? "")
    }
}

/// A key must only go to the address it is for.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

extension AI {
    /// Asks the service for its models, which works only with a good key. Returns the status, or 0 if it can't be reached.
    static func status(_ url: String, key: String) -> Int {
        guard let u = URL(string: url) else { return 0 }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15), code = 0
        if !key.isEmpty { r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        let done = DispatchSemaphore(value: 0), session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        session.dataTask(with: r) { _, answer, _ in code = (answer as? HTTPURLResponse)?.statusCode ?? 0; done.signal() }.resume()
        done.wait()
        session.finishTasksAndInvalidate()
        return code
    }
    /// The same rule as address() in ai.py: encrypted, unless it is on this Mac or the home network.
    static func goodAddress(_ text: String) -> Bool {
        guard let u = URLComponents(string: text), let host = u.host, !host.isEmpty, u.user == nil, u.query == nil else { return false }
        if u.scheme == "https" { return true }
        let near = host == "localhost" || host.hasSuffix(".local") || host.range(of: #"^(127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)[\d.]+$"#, options: .regularExpression) != nil
        return u.scheme == "http" && near
    }
    static func ollamaModels() -> [String]? {
        let out = sh("/usr/bin/curl", ["-s", "-m", "3", "http://127.0.0.1:11434/api/tags"]).1
        guard let j = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any], let list = j["models"] as? [[String: Any]] else { return nil }
        return list.compactMap { $0["name"] as? String }.sorted()
    }
}

extension Model {
    func lookForOllama() {
        Task {
            let found = await Task.detached { AI.ollamaModels() }.value
            aiForm.models = found; aiForm.looked = true
            if let found, !found.contains(aiForm.model) { aiForm.model = found.first ?? "" }
        }
    }

    /// Checks what was filled in, and only then lets the bot use it. Until then the old choice keeps working.
    func use(_ ai: AI) {
        func clean(_ s: String) -> String { s.components(separatedBy: .whitespacesAndNewlines).joined() }
        let key = clean(aiForm.key), model = clean(aiForm.model)
        let address = clean(aiForm.address).replacingOccurrences(of: #"(/chat/completions)?/*$"#, with: "", options: .regularExpression)
        perform("ai", keep: true) {
            var values = [("AI_PROVIDER", ai.rawValue)]
            switch ai {
            case .claude: break
            case .openai, .gemini:
                if key.isEmpty && !ai.filledIn { return "Paste the key first." }
                if !key.isEmpty {
                    switch AI.status(ai.base + "/models", key: key) {
                    case 200: values.append((ai.key!, key))
                    case 0: return "\(ai.name) can't be reached. Check the internet connection and try again."
                    case 400, 401, 403: return "\(ai.name) didn't accept that key. Copy all of it again, or make a new one."
                    case let code: return "\(ai.name) couldn't check the key (\(code)). Try again in a minute."
                    }
                }
            case .ollama:
                guard let have = AI.ollamaModels() else { return "Ollama isn't running. Open it on this Mac and try again." }
                guard have.contains(model) else { return "Download a model in Ollama first, then choose it here." }
                values.append((ai.model!, model))
            case .other:
                guard AI.goodAddress(address) else { return "That address isn't right. It starts with https://, or http:// if it's on this Mac or your own network." }
                guard !model.isEmpty else { return "Fill in the name of the model." }
                // A saved key is kept only for the address it was given for.
                let theKey = key.isEmpty && address == BotSettings.value(AI.address) ? BotSettings.value(ai.key!) : key
                let code = AI.status(address + "/models", key: theKey)
                if code == 0 { return "Nothing answers at that address." }
                if code == 401 || code == 403 { return "That service didn't accept the key." }
                values += [(AI.address, address), (ai.model!, model), (ai.key!, theKey)]
            }
            guard BotSettings.save(values) else { return "The choice couldn't be saved." }
            DispatchQueue.main.async { self.aiForm = .saved(ai) }
            return nil
        }
    }
}

extension Model {
    /// The step after the menu follows what is picked there, also before it is saved.
    func asPicked(_ s: Snapshot) -> Snapshot {
        guard let pick = aiForm.pick, pick != s.ai else { return s }
        var s = s; s.ai = pick; s.aiFilledIn = false
        return s
    }
    func checkAI(_ ai: AI) {
        aiWorks = nil
        perform("aiCheck", keep: true) {
            let trouble = ai.trouble()
            if trouble == nil { DispatchQueue.main.async { self.aiWorks = ai } }
            return trouble
        }
    }
}

struct KeepAI: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    var body: some View {
        if !snap.aiFilledIn { Text("Finish **Choose your AI** above first.").foregroundStyle(Color.fault) }
        else {
            if model.aiWorks == snap.ai { Text(snap.ai == .ollama ? "Ollama is open and has your model." : snap.ai == .other ? "It answers." : "\(snap.ai.name) accepts your key.").foregroundStyle(Color.live) }
            GuideButton(title: "Check it now", working: model.busy.contains("aiCheck")) { model.checkAI(snap.ai) }
        }
    }
}

struct AIPicker: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    var body: some View {
        let none = model.aiForm.pick == nil && snap.aiOpen, ai = model.aiForm.pick ?? snap.ai, inUse = ai == snap.ai && (ai == .claude || snap.aiFilledIn)
        VStack(alignment: .leading, spacing: 8) {
            Picker("AI", selection: Binding<AI?>(get: { none ? nil : ai }, set: { guard let new = $0 else { return }; model.aiForm = .saved(new); model.problem = nil; if new == .ollama { model.lookForOllama() } })) {
                if none { Text("Choose…").tag(AI?.none) }
                ForEach(AI.allCases) { Text($0.name).tag(AI?.some($0)) }
            }
            .labelsHidden().fixedSize().accessibilityLabel("AI to use")
            if none {} else if ai == .claude { claude(inUse) } else {
                ForEach(ai.about, id: \.self) { Text(.init($0)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
                if let (title, link) = ai.page { Button(title) { model.open(link) }.buttonStyle(Pill()) }
                fields(ai)
                if inUse { Text("In use now. Send your bot a message to try it.").foregroundStyle(Color.live).fixedSize(horizontal: false, vertical: true) }
                GuideButton(title: inUse ? "Save changes" : "Use \(ai == .other ? "it" : ai == .ollama ? "Ollama" : ai.name)", working: model.busy.contains("ai")) { model.use(ai) }
            }
        }
        .onAppear {
            if model.aiForm.pick == nil && !none { model.aiForm = .saved(ai) }
            if ai == .ollama && !model.aiForm.looked { model.lookForOllama() }
        }
    }

    @ViewBuilder private func claude(_ inUse: Bool) -> some View {
        Text("Needs a paid Claude plan. It works with **Claude Code**, Anthropic's own program, so you sign in and don't need a key.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
        if !snap.hasClaude {
            Text("Choose **Install Claude Code** and wait a minute or two. Then you can sign in here.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            GuideButton(title: "Install Claude Code", working: !model.busy.isEmpty) { model.installClaude() }
        } else if !snap.claudeSignedIn && !snap.claudeToken {
            Text("Choose **Sign in to Claude**. A window opens, then your browser. Sign in with the account that has the paid plan. You don't type anything in the window.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            GuideButton(title: "Sign in to Claude", working: false) { model.signInToClaude() }
        }
        if !inUse { GuideButton(title: "Use Claude", working: model.busy.contains("ai")) { model.use(.claude) } }
    }

    @ViewBuilder private func fields(_ ai: AI) -> some View {
        if ai == .ollama {
            if let models = model.aiForm.models, !models.isEmpty {
                Picker("Model", selection: $model.aiForm.model) { ForEach(models, id: \.self) { Text($0).tag($0) } }.fixedSize()
            } else if model.aiForm.looked {
                HStack {
                    Text(model.aiForm.models == nil ? "Ollama isn't running on this Mac." : "Ollama has no models yet.").foregroundStyle(Color.fault)
                    Button("Look again") { model.lookForOllama() }.buttonStyle(Pill())
                }
            }
        }
        if ai == .other {
            TextField(text: $model.aiForm.address, prompt: Text(verbatim: "Address, such as https://example.com/v1")) { Text("Address") }.textFieldStyle(.roundedBorder)
            TextField("Name of the model", text: $model.aiForm.model).textFieldStyle(.roundedBorder)
        }
        if ai.key != nil {
            SecureField(ai == .other ? "Key, if it needs one" : BotSettings.has(ai.key!) ? "Saved. Paste a new key to replace it" : "Paste the key here", text: $model.aiForm.key).textFieldStyle(.roundedBorder).onSubmit { model.use(ai) }
        }
    }
}
