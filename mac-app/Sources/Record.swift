// Recording a workflow: a small window at the top of the screen with Stop, then a box for its name.
// The bot does the recording and the saving (see workflows in bot.py). The buttons here leave it a note in a file, and it
// answers with `Mac Ctrl --recording on`, which tells the menu bar app what to show.
import AppKit
import SwiftUI

enum RecordNews {
    static let name = Notification.Name("com.local.maccontrol.recording")
    /// "--recording name 6"
    static func send(_ args: [String]) {
        guard let state = args.first else { return }
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: ["state": state, "text": args.count > 1 ? args[1] : ""], deliverImmediately: true)
        Thread.sleep(forTimeInterval: 0.1)
    }
}

@MainActor final class Recording: ObservableObject {
    enum Stage: Equatable { case off, starting, on(Date), naming(Int), saved(String), problem(String) }
    @Published private(set) var stage = Stage.off
    @Published var name = ""
    @Published private(set) var hint = ""
    @Published private(set) var waiting = false
    var onChange: (() -> Void)?
    private var patience: DispatchWorkItem?

    init(_ stage: Stage = .off, hint: String = "") { self.stage = stage; self.hint = hint }

    func start() { set(.starting); ask(["do": "start"]) }
    func stop() { ask(["do": "stop"]) }
    func save() { if !name.trimmingCharacters(in: .whitespaces).isEmpty { hint = ""; ask(["do": "save", "name": name]) } }
    func drop() { ask(["do": "drop"], answer: false); set(.off) }
    func close() { set(.off) }

    /// What the bot says
    func heard(_ state: String, _ text: String) {
        patience?.cancel(); waiting = false
        switch state {
        case "on": set(.on(Date()))
        case "name": name = ""; hint = ""; set(.naming(Int(text) ?? 0))
        case "again": hint = text; onChange?()  // the window grows
        case "saved": set(.saved(text))
        case "problem": set(.problem(text))
        default: set(.off)
        }
    }
    private func set(_ s: Stage) { stage = s; onChange?() }
    private func ask(_ what: [String: String], answer: Bool = true) {
        let file = home + "/.tg-agent/record-request.json"
        guard askBot(what) else { set(.problem("The Telegram bot isn't set up yet.")); return }
        guard answer else { return }
        waiting = true
        patience?.cancel()
        let late = DispatchWorkItem { [weak self] in
            try? FileManager.default.removeItem(atPath: file)  // or it would start by itself later
            self?.waiting = false
            self?.set(.problem("The Telegram bot didn't answer. Turn it on in Mac Ctrl, then try again."))
        }
        patience = late
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: late)
    }
}

struct RecordView: View {
    @ObservedObject var rec: Recording
    @FocusState private var typing: Bool
    var body: some View {
        Group {
            switch rec.stage {
            case .off: EmptyView()
            case .starting: HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Starting to record…") }
            case .on(let since):
                HStack(spacing: 10) {
                    Circle().fill(Color.alarm).frame(width: 9, height: 9).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) { Text("Recording").fontWeight(.semibold); Text(since, style: .timer).monospacedDigit().foregroundStyle(Color.soft) }
                        Text("Saves clicks, typing and pictures of the app you use, but not password boxes").font(.system(size: 11)).foregroundStyle(Color.soft)
                    }
                    Spacer(minLength: 6)
                    Button("Cancel") { rec.drop() }.buttonStyle(Pill())
                    Button(rec.waiting ? "Stopping…" : "Stop") { rec.stop() }.buttonStyle(Solid(height: 26)).disabled(rec.waiting)
                }
            case .naming(let n):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recorded \(n) step\(n == 1 ? "" : "s"). What should it be called?").fontWeight(.semibold)
                    TextField("Such as Morning report", text: $rec.name).textFieldStyle(.roundedBorder).focused($typing).onSubmit { rec.save() }
                        .accessibilityLabel("Name of the workflow")
                    if !rec.hint.isEmpty { Text(rec.hint).foregroundStyle(Color.fault).fixedSize(horizontal: false, vertical: true) }
                    HStack { Spacer(); Button("Don't save") { rec.drop() }.buttonStyle(Pill()); Button("Save") { rec.save() }.buttonStyle(Solid(height: 26)).disabled(rec.waiting || rec.name.trimmingCharacters(in: .whitespaces).isEmpty) }
                }
                .onAppear { typing = true }
            case .saved(let name):
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.live).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Saved").fontWeight(.semibold)
                        Text("In Telegram, send your bot: run \(name)").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("Done") { rec.close() }.buttonStyle(Pill())
                }
            case .problem(let text):
                HStack(spacing: 10) {
                    Text(text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button("OK") { rec.close() }.buttonStyle(Pill())
                }
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.ink)
        .padding(EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 12)).frame(width: 390, alignment: .leading)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.edge.opacity(0.7), lineWidth: 1) }
    }
}

/// Stays above other windows but leaves the app being recorded in front.
@MainActor final class RecordWindow {
    let rec = Recording()
    private var window: PanelWindow?

    init() { rec.onChange = { [weak self] in DispatchQueue.main.async { self?.show() } } }

    private func show() {
        guard rec.stage != .off else { window?.orderOut(nil); window = nil; return }
        let view = NSHostingView(rootView: RecordView(rec: rec))
        view.sizingOptions = [.intrinsicContentSize]
        let w = window ?? PanelWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = true; w.level = .statusBar
        w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false; w.isMovableByWindowBackground = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.contentView = view
        let size = view.fittingSize, place = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        w.setFrame(NSRect(x: place.midX - size.width / 2, y: place.maxY - size.height - 8, width: size.width, height: size.height), display: true)
        window = w
        w.orderFrontRegardless()
        if case .naming = rec.stage { w.makeKey() }
    }
}
