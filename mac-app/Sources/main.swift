// Mac Ctrl: menu bar app for the Mac remote agents.
//
// Two modes, one binary (so macOS sees ONE app identity for permissions):
//   Mac Ctrl                 -> menu bar panel (see Panel.swift)
//   Mac Ctrl --run <cmd...>  -> service runner used by launchd: starts <cmd> as a child and waits.
//                                  The child inherits this app's Screen Recording / Accessibility /
//                                  Full Disk Access permissions, because this app is the
//                                  "responsible process" macOS checks.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SwiftUI

#if PREVIEW
let home = ProcessInfo.processInfo.environment["MC_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path  // tests use one of their own
#else
let home = FileManager.default.homeDirectoryForCurrentUser.path
#endif
let uid = getuid()
let appBinary = Bundle.main.executablePath ?? CommandLine.arguments[0]
let appName = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "Mac Ctrl"  // "Mac Ctrl (dev)" when built with dev.sh

// ------------------------------------------------------------------ service runner mode
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--run" {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
    child.arguments = Array(CommandLine.arguments.dropFirst(3))
    child.environment = ProcessInfo.processInfo.environment.merging(["MC_APP": Bundle.main.bundlePath]) { $1 }  // whose permissions it has
    child.currentDirectoryURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    // stdout/stderr are inherited, so launchd's log files keep working
    var sources: [DispatchSourceSignal] = []
    for sig in [SIGTERM, SIGINT, SIGHUP] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { if child.isRunning { kill(child.processIdentifier, sig) } }
        src.resume()
        sources.append(src)
    }
    child.terminationHandler = { p in exit(p.terminationStatus) }
    do { try child.run() } catch {
        FileHandle.standardError.write("Mac Ctrl: couldn't start \(CommandLine.arguments[2]): \(error)\n".data(using: .utf8)!)
        exit(127)
    }
    dispatchMain()
}

// ------------------------------------------------------------------ permissions report mode
// `Mac Ctrl --perms` prints {"screen":true,...} for the dashboard. Run as a child of the services,
// it reports the permissions they actually have.
/// Full Disk Access: these folders are only listable with it. (The user TCC.db isn't at its old path on
/// recent macOS, so probing that file always reported "no".)
func hasFullDiskAccess() -> Bool {
    var found = false
    for rel in ["Library/Safari", "Library/Mail", "Library/Messages"] {
        let p = NSHomeDirectory() + "/" + rel
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { continue }
        // Every one must open: someone may have chosen just one of these folders. Stops at the first that doesn't.
        guard (try? FileManager.default.contentsOfDirectory(atPath: p)) != nil else { return false }
        found = true
    }
    if found { return true }
    // A Mac that has none of those yet: any one of these says it too.
    let other = ["Library/Suggestions", "Library/IdentityServices", "Library/HomeKit"].map { NSHomeDirectory() + "/" + $0 }.first { FileManager.default.fileExists(atPath: $0) }
    return other.map { (try? FileManager.default.contentsOfDirectory(atPath: $0)) != nil } ?? false
}

if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--perms" {
    let click = Control.allowsAny  // also true if only some apps were chosen
    let apps = click && !Control.allowsAll ? Control.chosen() : []
    print("{\"screen\":\(CGPreflightScreenCaptureAccess()),\"accessibility\":\(click),\"apps\":\(json(apps)),\"disk\":\(hasFullDiskAccess()),\"folders\":\(json(Folders.saved))}")
    exit(0)
}
func json(_ list: [String]) -> String { (try? JSONEncoder().encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]" }
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--can-control" {  // "--can-control front" or "--can-control x y"
    print(Control.report(Array(CommandLine.arguments.dropFirst(2))))
    exit(0)
}
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--cursor" {  // "--cursor click x y": show where the agent is about to click
    Cursor.send(Array(CommandLine.arguments.dropFirst(2)))
    exit(0)
}
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--recording" {  // "--recording on": what the recording window shows
    RecordNews.send(Array(CommandLine.arguments.dropFirst(2)))
    exit(0)
}
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--stream" {  // "--stream 1280": the dashboard's live picture
    ScreenStream.run(Array(CommandLine.arguments.dropFirst(2)))
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--hear" {  // "--hear voice.oga": what is said in it
    Hear.run(CommandLine.arguments[2])
}
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--folders" {  // which of the usual folders open
    print(json(Folders.readable()))
    exit(0)
}

// ------------------------------------------------------------------ menu bar app
#if PREVIEW
// Preview builds draw the panel to pictures, or with --live show the real panel for this Mac.
if !CommandLine.arguments.contains("--live") {
    MainActor.assumeIsolated { renderPreviews(to: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".") }
}
#endif
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
app.run()
