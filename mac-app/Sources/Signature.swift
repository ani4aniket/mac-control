// macOS gives permissions to a signature, not to a name. Releases up to 2.14 had a new signature each time, so after an
// update the old switches still looked on in System Settings but did nothing, and switching them again didn't help.
// Since 2.15 all releases share one certificate (see build.sh), and this clears the switches that went stale.
import Foundation
import Security

enum Signature {
    private static let key = "signature"

    /// What macOS recognizes this app by. The same for every build made with one certificate.
    static let now: String = {
        var me: SecCode?, file: SecStaticCode?, rule: SecRequirement?, text: CFString?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &file) == errSecSuccess, let file,
              SecCodeCopyDesignatedRequirement(file, [], &rule) == errSecSuccess, let rule,
              SecRequirementCopyString(rule, [], &text) == errSecSuccess, let text else { return "" }
        return text as String
    }()

    /// The first time this signature runs, whatever is missing can only have old switches: remove those, so that
    /// Allow… starts clean. Permissions that work are left alone.
    static func forgetOldSwitches(_ signature: String = now, missing: () -> [Permission] = Permission.missing,
                                  reset: (String) -> Void = { sh("/usr/bin/tccutil", ["reset", $0, Bundle.main.bundleIdentifier ?? ""]) }) {
        let d = UserDefaults.standard
        guard !signature.isEmpty, d.string(forKey: key) != signature else { return }
        let stale = missing()
        d.set(signature, forKey: key)  // before the reset, in case macOS closes the app for it
        for p in stale { reset(p.service) }
    }

    /// After an update, a permission that worked before and doesn't now has a switch that looks on but does nothing.
    /// Looks twice, because clearing one that works would be worse than leaving an old one.
    static func forgetBroken(worked: [Permission], missing: () -> [Permission] = Permission.missing, pause: Double = 2,
                             reset: (String) -> Void = { sh("/usr/bin/tccutil", ["reset", $0, Bundle.main.bundleIdentifier ?? ""]) }) {
        func broken() -> [Permission] { let m = missing(); return worked.filter { m.contains($0) } }
        guard !worked.isEmpty, !broken().isEmpty else { return }
        Thread.sleep(forTimeInterval: pause)
        for p in broken() { reset(p.service) }
    }
}

/// The app was replaced by a newer one while it was open. macOS then keeps running the old one, and opening the new
/// one only brings the old one forward.
enum Replaced {
    private static func file() -> [UInt64]? {
        var s = stat()
        return stat(appBinary, &s) == 0 ? [UInt64(s.st_ino), UInt64(s.st_size), UInt64(s.st_mtimespec.tv_sec)] : nil
    }
    private static let mine = file()
    static func remember() { _ = mine }
    /// Only when the new one is completely there and signed like this one.
    static var ready: Bool {
        guard runsFromApplications, let mine, let now = file(), now != mine, !Signature.now.isEmpty else { return false }
        return sh("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + Signature.now, Bundle.main.bundlePath], timeout: 60).0 == 0
    }
    static func openNew() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; exec /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
    }

    /// True the first time a version runs.
    static let isNewVersion: Bool = {
        let now = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "", d = UserDefaults.standard
        defer { d.set(now, forKey: "openedBuild") }
        return d.string(forKey: "openedBuild") != now
    }()
}

extension Permission {
    var service: String { self == .screen ? "ScreenCapture" : self == .accessibility ? "Accessibility" : "SystemPolicyAllFiles" }
}
