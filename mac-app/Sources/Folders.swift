// macOS 27.3 and later let people give an app chosen folders instead of Full Disk Access.
// macOS has no way to ask which folders were chosen, so when the person says they did it,
// the app tries to open the usual ones and remembers those that work.
import Foundation
import SwiftUI

enum Folders {
    /// Permissions belong to this signature, so an app with another one has to ask again.
    private static var build: String { Signature.now }
    static var saved: [String] {
        let d = UserDefaults.standard
        return d.string(forKey: "foldersBuild") == build ? d.stringArray(forKey: "folders") ?? [] : []
    }
    static func save(_ names: [String]) {
        UserDefaults.standard.set(names, forKey: "folders")
        UserDefaults.standard.set(build, forKey: "foldersBuild")
    }

    /// Really opens each folder. macOS may ask about ones that weren't chosen, so only do this when the person asks.
    static func readable() -> [String] {
        let base = NSHomeDirectory()
        var all = ["Desktop", "Documents", "Downloads"].map { ($0, base + "/" + $0) }
        let drives = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsInternalKey], options: .skipHiddenVolumes) ?? []
        for v in drives where v.path.hasPrefix("/Volumes/") { all.append((v.lastPathComponent, v.path)) }
        return all.filter { (try? FileManager.default.contentsOfDirectory(atPath: $0.1)) != nil }.map(\.0)
    }
    static func names(_ n: [String]) -> String { n.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }
}

extension Model {
    func useChosenFolders() {
        perform("folders", keep: true) {
            // A fresh copy, because macOS caches the answers inside a running one. It waits if macOS asks something.
            let out = freshCopy(["--folders"], timeout: 180).1
            guard let line = out.split(separator: "\n").last, let found = try? JSONDecoder().decode([String].self, from: Data(line.utf8)) else {
                return "The folders couldn't be checked. If macOS is asking about a folder, answer it and try again."
            }
            guard !found.isEmpty else {
                return "Mac Ctrl can't open Desktop, Documents, Downloads or an external drive yet. Choose Allow…, then Choose Folders, and pick at least one of them."
            }
            Folders.save(found)
            return nil
        }
    }
}

/// The buttons for a permission that isn't allowed yet.
struct AllowButtons: View {
    @ObservedObject var model: Model
    let permission: Permission
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button("Allow…") { model.allow(permission) }.buttonStyle(Pill()).accessibilityLabel("Allow \(permission.title)")
            if let at = model.asked[permission] {
                TimelineView(.periodic(from: at, by: 5)) { now in
                    if now.date.timeIntervalSince(at) > 14 {
                        Button("It's on already") { model.startOver(permission) }.buttonStyle(Pill()).disabled(model.busy.contains("permission"))
                            .help("Looks again. If it still doesn't work, clears the old switch, which may belong to another version, and asks again")
                    }
                }
            }
            if permission == .disk {
                if model.busy.contains("folders") { ProgressView().controlSize(.small) }
                else { Button("I chose folders") { model.useChosenFolders() }.buttonStyle(Pill()).help("Use the folders you picked in System Settings instead of Full Disk Access") }
            }
        }
    }
}
