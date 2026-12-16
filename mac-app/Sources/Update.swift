// Tells the person when a newer version is on GitHub. It only looks and links: an update makes macOS ask for the
// permissions again, so it should be installed on purpose, by someone at the Mac.
import AppKit
import SwiftUI

struct Update: Codable, Equatable {
    var version: String, news: String
    static let page = URL(string: "https://github.com/ani4aniket/mac-control/releases/latest")!
    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    static let key = "lookForUpdates"
    #if PREVIEW
    static let source = URL(string: ProcessInfo.processInfo.environment["MC_RELEASE"] ?? "https://nothing.invalid")!
    #else
    static let source = URL(string: "https://api.github.com/repos/ani4aniket/mac-control/releases/latest")!
    #endif

    /// What GitHub says about the latest release. Nil if there is nothing to download in it yet.
    init?(_ data: Data) {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = j["tag_name"] as? String,
              tag.range(of: #"^v?\d+(\.\d+){1,2}$"#, options: .regularExpression) != nil,
              (j["assets"] as? [[String: Any]] ?? []).contains(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true && $0["state"] as? String == "uploaded" }) else { return nil }
        version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        // The bold names at the start of the list in the release notes
        news = (j["body"] as? String ?? "").components(separatedBy: .newlines).compactMap { line in
            guard line.hasPrefix("- **"), let end = line.dropFirst(4).range(of: "**") else { return nil }
            return line.dropFirst(4)[..<end.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: ":. "))
        }.prefix(3).joined(separator: ", ")
    }

    /// 2.10 is newer than 2.9.
    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }
    var isNew: Bool { Update.isNewer(version, than: Update.current) }

    static var saved: Update? {
        get { UserDefaults.standard.data(forKey: "latestRelease").flatMap { try? JSONDecoder().decode(Update.self, from: $0) }.flatMap { $0.isNew ? $0 : nil } }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "latestRelease") }
    }
}

extension Model {
    /// Every 6 hours by itself, or at once with "Check for updates".
    func lookForUpdate(now: Bool = false) {
        let wanted = UserDefaults.standard.object(forKey: Update.key) as? Bool ?? true
        guard !checking, now || (wanted && abs(updateAsked.timeIntervalSinceNow) > 6 * 3600) else { return }
        updateAsked = Date()
        if now { checking = true; updateAnswer = nil }
        Task {
            let answer = try? await URLSession.shared.data(for: URLRequest(url: Update.source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
            let found = answer.flatMap { ($0.1 as? HTTPURLResponse)?.statusCode == 200 ? Update($0.0) : nil }
            if let found { Update.saved = found; update = Update.saved }
            else { updateAsked = Date().addingTimeInterval(-5 * 3600) }  // no answer: try again in an hour
            if now {
                checking = false
                updateAnswer = found == nil ? "GitHub couldn't be reached. Try again later." : update == nil ? "You have the latest version." : nil
            }
        }
    }
}

/// In the panel, under the status.
struct UpdateRow: View {
    let update: Update
    var body: some View {
        Row(title: "Version \(update.version) is out", note: (update.news.isEmpty ? "" : "New: \(update.news). ") + "Install it at this Mac: macOS asks for permissions again.") {
            Image(systemName: "arrow.down").font(.system(size: 13, weight: .semibold))
        } control: {
            Button("Get it") { NSWorkspace.shared.open(Update.page) }.buttonStyle(Pill())
        }
        .padding(.vertical, 4)
    }
}
