// Light or dark for the app's own windows. It follows the Mac until someone chooses with Dark mode in the gear menu.
import AppKit

enum Theme {
    static let key = "theme"   // "light" or "dark"; missing: the same as the Mac

    static func apply() {
        let chosen = UserDefaults.standard.string(forKey: key)
        NSApp.appearance = chosen == "dark" ? NSAppearance(named: .darkAqua) : chosen == "light" ? NSAppearance(named: .aqua) : nil
    }

    /// Choosing what the Mac already uses means following it again, so there is always a way back.
    static func choose(dark: Bool) {
        let mac = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        if dark == mac { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(dark ? "dark" : "light", forKey: key) }
        apply()
    }
}
