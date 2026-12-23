// The panel's second tab: things to do with the Mac beyond reaching it. Recorded workflows.
// What the bot remembers is only on the dashboard's Tools page. The bot owns the list. The app only reads it, and leaves the bot a note to change or run something (see watch_app in bot.py).
import SwiftUI

enum PanelTab: String, CaseIterable { case services = "Services", tools = "Tools" }

struct Tools: Equatable {
    struct Workflow: Identifiable, Equatable { let id, name: String; let steps: Int }
    var workflows: [Workflow] = []   // the most recent first
    static let shown = 3   // the rest is on the dashboard's Tools page

    static func read() -> Tools {
        func list(_ name: String) -> [[String: Any]] {
            guard let d = FileManager.default.contents(atPath: home + "/.tg-agent/" + name) else { return [] }
            return (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] ?? []
        }
        func used(_ w: [String: Any]) -> Int { max(w["ran"] as? Int ?? 0, w["made"] as? Int ?? 0) }
        return Tools(
            workflows: list("workflows.json").sorted { used($0) > used($1) }.compactMap { w in
                guard let id = w["id"] as? String, let name = w["name"] as? String else { return nil }
                return Workflow(id: id, name: name, steps: (w["steps"] as? [Any])?.count ?? 0)
            })
    }
}

/// Leaves the bot a note. It looks twice a second.
@discardableResult func askBot(_ what: [String: String]) -> Bool {
    guard let d = try? JSONEncoder().encode(what) else { return false }
    return (try? d.write(to: URL(fileURLWithPath: home + "/.tg-agent/record-request.json"), options: .atomic)) != nil
}

extension Model {
    func loadTools() { let now = Tools.read(); if now != tools { tools = now } }
    func runWorkflow(_ w: Tools.Workflow) { closePanel?(); askBot(["do": "run", "id": w.id]) }
    func deleteWorkflow(_ w: Tools.Workflow) { tools.workflows.removeAll { $0.id == w.id }; askBot(["do": "delete", "id": w.id]) }
}

struct Tabs: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 3) {
            ForEach(PanelTab.allCases, id: \.self) { t in
                let on = model.tab == t
                Button { model.tab = t; if t == .tools { model.loadTools() } } label: {
                    Text(t.rawValue).font(.system(size: 12, weight: on ? .semibold : .medium)).foregroundStyle(on ? Color.ink : Color.soft)
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background(on ? Color.paper : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay { if on { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.edge.opacity(0.6), lineWidth: 1) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3).background(Color.card, in: RoundedRectangle(cornerRadius: 11))
    }
}

struct ToolsTab: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    var body: some View {
        let list = model.tools.workflows
        Card {
            SectionTitle("Workflows")
            Row(title: "Record a task", note: !snap.telegramInstalled ? "Needs the Telegram bot" : snap.telegramOn ? "Do it once here, then run it from Telegram" : "The Telegram bot is off") {
                Image(systemName: "record.circle").font(.system(size: 14, weight: .medium)).foregroundStyle(snap.telegramOn ? Color.alarm : Color.soft)
            } control: {
                if !snap.telegramInstalled { Button("Set up") { model.showGuide?(.telegram) }.buttonStyle(Pill()) }
                else if !snap.telegramOn { Button("Turn on") { model.set(.telegram, true) }.buttonStyle(Pill()).disabled(model.busy.contains(Switch.telegram.rawValue)) }
                else { Button("Record") { model.record?() }.buttonStyle(Pill()) }
            }
            ForEach(list.prefix(Tools.shown)) { w in
                    Row(title: w.name, note: "\(w.steps) step\(w.steps == 1 ? "" : "s")") {
                        Image(systemName: "play.rectangle").font(.system(size: 14, weight: .medium))
                    } control: {
                        Button("Run") { model.runWorkflow(w) }.buttonStyle(Pill()).disabled(!snap.telegramOn).accessibilityLabel("Run \(w.name)")
                        Menu { Button("Delete “\(w.name)”", role: .destructive) { model.deleteWorkflow(w) } } label: {
                            Image(systemName: "ellipsis").frame(width: 20, height: 22).contentShape(Rectangle())
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(!snap.telegramOn)
                        .foregroundStyle(Color.soft).accessibilityLabel("More for \(w.name)")
                    }
                }
            all(list.count)
            if let first = list.first { note("From your phone, send your bot: run \(first.name). Progress and questions are in Telegram.") }
            Color.clear.frame(height: 7)
        }
    }
    @ViewBuilder private func all(_ count: Int) -> some View {
        if count > Tools.shown {
            Button { model.openDashboard("tools"); model.closePanel?() } label: {
                HStack(spacing: 4) { Text("All \(count) workflows in the dashboard"); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) }
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(snap.dashboardOn ? Color.live : Color.soft).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!snap.dashboardOn).padding(.leading, 50).padding(.vertical, 5)
        }
    }
    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 11)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.top, 3)
    }
}
