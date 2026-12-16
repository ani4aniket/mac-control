// Until version 2.9 this app was called Mac Control. This moves a Mac that had that app over to Mac Ctrl.
// The bundle identifier, the services and their settings kept their names, so nothing has to be set up again.
import AppKit
import ServiceManagement

private let oldApp = URL(fileURLWithPath: "/Applications/Mac Control.app")

/// Call after the services point at this app. The old app goes to the Trash only when nothing needs it any more;
/// if a step fails it stays, everything keeps working, and the next launch tries again.
func moveFromOldName() {
    #if !PREVIEW
    guard Bundle.main.bundlePath == "/Applications/Mac Ctrl.app", let id = Bundle.main.bundleIdentifier else { return }
    // Two menu bar icons would be confusing. The services run as separate processes and carry on.
    for a in NSRunningApplication.runningApplications(withBundleIdentifier: id) where a.bundleURL?.path == oldApp.path { a.terminate() }
    DispatchQueue.global(qos: .utility).async {
        guard refresh(.dashboard, installedCopy: "\(home)/.mac-control/app/mac-control/app.py", script: "mac-control/install.sh",
                      copy: ["mac-control", "telegram-agent"], to: "\(home)/.mac-control/app"),
              refresh(.telegram, installedCopy: "\(home)/.tg-agent/bot.py", script: "telegram-agent/install.sh",
                      copy: ["telegram-agent/bot.py", "telegram-agent/chat.py"], to: "\(home)/.tg-agent"),
              Bundle(url: oldApp)?.bundleIdentifier == id else { return }
        let atLogin = SMAppService.mainApp.status == .enabled
        guard (try? FileManager.default.trashItem(at: oldApp, resultingItemURL: nil)) != nil else { return }
        if atLogin { try? SMAppService.mainApp.unregister(); try? SMAppService.mainApp.register() }  // it pointed at the old app
    }
    #endif
}

/// The installed copy of a service looks for the app by its old name: replace it. A service that is on is installed
/// again, which restarts it. One that is off only gets the new files and stays off.
private func refresh(_ s: Service, installedCopy: String, script: String, copy: [String], to folder: String) -> Bool {
    guard s.installed, let code = try? String(contentsOfFile: installedCopy, encoding: .utf8), code.contains(oldApp.path) else { return true }
    if s.loaded {
        let (rc, out) = sh("/bin/zsh", ["\(servicesFolder)/\(script)"], timeout: 600)
        writeLog(out, "rename.log")
        return rc == 0
    }
    return copy.allSatisfy {
        sh("/usr/bin/rsync", ["-a", "--exclude", ".env", "\(servicesFolder)/\($0)", folder + "/"]).0 == 0
    }
}
