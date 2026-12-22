// The About window. Uninstall lives here, at the bottom, so nobody chooses it by accident.
import AppKit
import SwiftUI

struct About: View {
    @ObservedObject var model: Model
    @AppStorage(Update.key) private var lookForUpdates = true
    static let width: CGFloat = 280
    private func info(_ key: String) -> String { Bundle.main.infoDictionary?[key] as? String ?? "" }
    private let site = URL(string: "https://ani4aniket.github.io/mac-control/")!

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: appLogo).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
            Text(appName).font(.system(size: 17, weight: .semibold)).tracking(-0.3).padding(.top, 10)
            Text("Version \(info("CFBundleShortVersionString"))").foregroundStyle(Color.soft).textSelection(.enabled).padding(.top, 2)
            Text("Reach your Mac from your phone, over your own private network.")
                .multilineTextAlignment(.center).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true).padding(.top, 12)
            HStack(spacing: 8) {
                Button("Website") { NSWorkspace.shared.open(site) }.buttonStyle(Pill())
                Button(model.checking ? "Checking…" : "Check for updates") { model.lookForUpdate(now: true) }.buttonStyle(Pill()).disabled(model.checking)
            }
            .padding(.top, 14)
            if let u = model.update {
                Text("Version \(u.version) is out.").fontWeight(.medium).padding(.top, 12)
                Button("Get it") { NSWorkspace.shared.open(Update.page) }.buttonStyle(Solid()).padding(.top, 8)
            } else if let a = model.updateAnswer {
                Text(a).font(.system(size: 11)).foregroundStyle(Color.soft).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            }
            Toggle("Look for new versions by itself", isOn: $lookForUpdates).toggleStyle(.checkbox).font(.system(size: 11)).foregroundStyle(Color.soft).padding(.top, 14)
            if model.snap?.inApplications == true {
                Rectangle().fill(Color.edge.opacity(0.5)).frame(height: 1).padding(.top, 20)
                Button(model.busy.contains("uninstall") ? "Uninstalling…" : "Uninstall…") { model.askToUninstall() }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.soft).disabled(!model.busy.isEmpty)
                    .padding(.top, 12)
                if let p = model.problem {
                    Text(p).font(.system(size: 11)).foregroundStyle(Color.fault).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                }
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.ink)
        .padding(EdgeInsets(top: 34, leading: 26, bottom: 16, trailing: 26))
        .frame(width: About.width).background(Color.paper)
    }
}
