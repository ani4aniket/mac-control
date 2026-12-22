// Local network sharing, without Tailscale: an optional switch, off by default. The dashboard does the work (mac-control/lan.py).
// It warns first, because anyone on the same network can then reach the sign-in page. The dashboard has the same switch.
import AppKit
import SwiftUI

struct Lan: Equatable {
    var on = false
    var works = false           // on, and this is the network where it was turned on
    var link: String?, link2: String?   // by the Mac's name, and by its number
    var fingerprint = "", problem = ""
    var openOn: String?         // the device that has the dashboard open this way now
    var phoneSignedIn = false

    static func ask(_ path: String) -> [String: Any] { Tailnet.json(sh("/usr/bin/curl", ["-s", "-m", "6", dashboardURL.absoluteString + path]).1) }

    static func read() -> Lan {
        let j = ask("/api/lan")
        var l = Lan(on: j["on"] as? Bool ?? false, works: j["works"] as? Bool ?? false, link: j["link"] as? String, link2: j["link2"] as? String,
                    fingerprint: j["fingerprint"] as? String ?? "", problem: j["problem"] as? String ?? "")
        guard l.on else { return l }
        for v in ask("/api/visits")["visits"] as? [[String: Any]] ?? [] {
            guard let kind = v["lan"] as? String, !kind.isEmpty, let ago = v["ago"] as? Int else { continue }
            if ago <= 40 && (l.openOn == nil || kind != "Your device") { l.openOn = kind }
            if kind != "Your device" && v["signed_in"] as? Bool == true { l.phoneSignedIn = true }
        }
        return l
    }
}

extension Model {
    func askForLan() {
        let a = NSAlert()
        a.messageText = "Share the dashboard on this Wi-Fi?"
        a.informativeText = "Anyone on this network can then open the sign-in page of a dashboard that controls this whole Mac. Turn it on only at home, on a Wi-Fi you trust. Never in a hostel, office, school or café.\n\nIt works only on this network, and your phone will warn about the certificate. Tailscale is safer and also works away from home."
        a.alertStyle = .warning
        a.addButton(withTitle: "Cancel")       // Return chooses this one
        a.addButton(withTitle: "Turn It On")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertSecondButtonReturn { setLan(true) }
    }

    func setLan(_ on: Bool) {
        guard !busy.contains("lan") else { return }
        busy.insert("lan"); problem = nil
        var r = URLRequest(url: dashboardURL.appendingPathComponent("api/lan"), timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["on": on, "token": loginToken ?? ""] as [String: Any])
        Task {
            let answer = try? await URLSession.shared.data(for: r)
            busy.remove("lan")
            if on { closeExtras(); extra = .lan } else if extra == .lan { extra = nil }
            if (answer?.1 as? HTTPURLResponse)?.statusCode != 200 {
                let j = answer.flatMap { try? JSONSerialization.jsonObject(with: $0.0) as? [String: Any] }
                problem = j?["error"] as? String ?? "The dashboard didn't answer. Choose Check and fix, then try again."
            }
            refresh()
        }
    }
}

/// The switch in the panel, and under it the code to scan.
struct LanRow: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    var body: some View {
        let lan = snap.lan, open = model.extra == .lan && lan.works
        Row(dim: !lan.on, title: "Local network sharing", note: !lan.on ? "Off. Works without Tailscale" : lan.works ? "On for this Wi-Fi only" : lan.problem.isEmpty ? "Paused: not the Wi-Fi you chose" : lan.problem, warn: lan.on && !lan.works) {
            Image(systemName: lan.on && !lan.works ? "wifi.slash" : "wifi").font(.system(size: 14, weight: .medium)).foregroundStyle(lan.works ? Color.live : Color.soft)
        } control: {
            if model.busy.contains("lan") { ProgressView().controlSize(.small) }
            else if lan.works {
                Button { if open { model.extra = nil } else { model.closeExtras(); model.extra = .lan } } label: {
                    Image(systemName: "qrcode").font(.system(size: 13)).foregroundStyle(open ? Color.live : Color.soft).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Show the code to scan").accessibilityLabel("Show the code to scan")
            }
            Toggle("Local network sharing", isOn: Binding(get: { lan.on }, set: { if $0 { model.askForLan() } else { model.setLan(false) } }))
                .toggleStyle(Slide()).disabled(model.busy.contains("lan") || !snap.dashboardOn)
        }
        if lan.on && !lan.works && lan.problem.isEmpty {
            Button("Use it on this Wi-Fi instead…") { model.askForLan() }.buttonStyle(Pill()).padding(EdgeInsets(top: 2, leading: 50, bottom: 6, trailing: 12))
        }
        if open, let l = lan.link {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    QRCode(link: l, size: 84, label: "Code for the local network link")
                    Text("Scan with a phone on the same Wi-Fi. It warns that the connection isn't private: choose **Show Details**, then **visit this website**.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                }
                Text(lan.link2 ?? l).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                Text("Then type a code from **Sign-in code** below.").foregroundStyle(Color.soft)
            }
            .font(.system(size: 11)).padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10)).padding(.horizontal, 8).padding(.vertical, 4)
        }
    }
}

/// The buttons under the step in the Setup guide.
struct LanStep: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    var body: some View {
        let lan = snap.lan, working = model.busy.contains("lan")
        if !snap.dashboardOn { Text("Finish step 3 first, and turn on the dashboard.").foregroundStyle(Color.fault) }
        else if !lan.on { GuideButton(title: "Turn it on…", working: working) { model.askForLan() } }
        else {
            if let l = lan.link {
                HStack(spacing: 14) {
                    QRCode(link: l, size: 90, label: "Code for the local network link")
                    SignInCode(model: model, snap: snap)
                }
                Text("Doesn't load? Type this in the phone's browser: **\(lan.link2 ?? l)**").textSelection(.enabled).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                Text("To be sure it's really this Mac, compare the certificate's SHA-256 on the phone: \(lan.fingerprint)")
                    .font(.system(size: 10)).textSelection(.enabled).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(lan.problem.isEmpty ? "Paused: this isn't the network where you turned it on. It works again there by itself." : lan.problem).foregroundStyle(Color.fault).fixedSize(horizontal: false, vertical: true)
                Button("Use it on this network instead…") { model.askForLan() }.buttonStyle(Pill()).disabled(working)
            }
            Button(working ? "Working…" : "Turn it off") { model.setLan(false) }.buttonStyle(Pill()).disabled(working)
        }
    }
}

struct SignInCode: View {
    @ObservedObject var model: Model
    let snap: Snapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.guideCode && !model.code.isEmpty {
                Text(model.code).font(.system(size: 21, weight: .semibold, design: .monospaced)).tracking(3).textSelection(.enabled)
                    .accessibilityLabel(model.code.map(String.init).joined(separator: " "))
                Text("Works once, for 5 minutes.").font(.system(size: 11)).foregroundStyle(Color.soft)
            }
            Button(model.guideCode && !model.code.isEmpty ? "New code" : "Get a sign-in code") { model.guideCode = model.newCode() }.buttonStyle(Pill()).disabled(!snap.dashboardOn)
        }
    }
}
