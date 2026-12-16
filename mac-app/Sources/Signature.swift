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
}

private extension Permission {
    var service: String { self == .screen ? "ScreenCapture" : self == .accessibility ? "Accessibility" : "SystemPolicyAllFiles" }
}
