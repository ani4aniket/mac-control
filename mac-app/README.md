# Mac Ctrl, the menu bar app

Shows whether this Mac can be reached from your phone and, if not, what is wrong and the one button that fixes it.
It also switches the dashboard, the Telegram bot and Keep awake on and off.

## Install it on a Mac

Needs macOS 14 or later. Open the disk image, drag **Mac Ctrl** to **Applications** and open it. If macOS blocks it, go to System Settings, Privacy & Security, and choose **Open Anyway**.

The **Setup guide** then opens by itself (later: gear menu, **Setup guide**). It does the work with a button per step, without Terminal: dashboard, Homebrew and tools, Tailscale, sharing, permissions, the phone, and optionally the Telegram bot and Claude Code.

The services start at login and again if they crash. One you turn off stays off until you turn it on.

## Share it

Run `./build.sh` and send `build/Mac Ctrl <version>.dmg`. It contains the app and `Read me first.txt`, which covers the **Open Anyway** step, setup and removal. The build stops if a sign-in value or your user name ended up in the app.

## Build it

| Command | Result |
|---|---|
| `./build.sh` | Disk image in `build/`. Changes nothing else. |
| `./build.sh --install` | Also replaces the copy in Applications. Permissions then have to be granted again, at the Mac. |
| `./build.sh --preview <folder>` | Pictures of every state of the panel. |

### Try changes on your own Mac

| Command | Result |
|---|---|
| `./dev.sh --cert` | Once. Makes a certificate in your keychain, so macOS keeps the app's permissions from one build to the next. |
| `./dev.sh` | Builds this folder, installs it as **Mac Ctrl (dev)** and opens it. Takes seconds and needs no disk image. |
| `./dev.sh --watch` | The same each time you save a file, in the app, the dashboard or the bot. Ctrl+C stops it. |

**Mac Ctrl (dev)** is a separate app with its own permissions, so the released **Mac Ctrl** can stay installed. They share one setup, so opening one closes the other. Don't share these builds: they only run on your kind of processor.

`build.sh` signs with the certificate from `./dev.sh --cert`. Use the same one for every release, and keep a copy of it: with another one, everybody has to allow the permissions again. An Apple Developer account also removes the **Open Anyway** step. `build.sh` says which two settings to use. Build after finishing any change to `mac-control/` or `telegram-agent/`, because copies of both go inside the app.

## Code

| File | Holds |
|---|---|
| `Sources/main.swift` | `--run` (runs a service with this app's permissions) and `--perms`. The services depend on both: don't change how they behave. |
| `Sources/System.swift` | Services, Tailscale, permissions |
| `Sources/Model.swift` | What each state says, and what each control does |
| `Sources/Panel.swift` | The panel |
| `Sources/Guide.swift` | The setup guide: steps, wording, when each is done |
| `Sources/Setup.swift` | What the guide does: official installers, tools, Telegram form, Claude Code |
| `Sources/Connection.swift` | **Fix it**: repairs the way from the phone to the dashboard, step by step, and tests the link |
| `Sources/Trouble.swift` | Why a setup step failed, in one sentence, and the repairs for the dashboard, the bot, Homebrew and Apple's tools |
| `Sources/Signature.swift` | Clears permissions that stopped counting after an update |
| `Sources/Update.swift` | Looks for a newer release on GitHub and shows it in the panel and About |
| `Sources/Voice.swift` | Voice control: downloads and checks Whisper's speech model |
| `Sources/Hear.swift` | `--hear <file>`: what is said in a recording, as macOS hears it |
| `Sources/Folders.swift` | **I chose folders**: accepts chosen folders instead of Full Disk Access (macOS 27.3) |
| `Sources/Apps.swift` | Accepts chosen apps instead of control over every app, and checks one app before a click (macOS 27.3) |
| `Sources/Quit.swift` | **Quit…** in the gear menu. Stops everything, and remembers what to turn on next time |
| `Sources/About.swift` | **About Mac Ctrl**, with Uninstall at the bottom |
| `Sources/Uninstall.swift` | **Uninstall…** in the About window. Everything goes to the Trash; the setup only if asked |
| `Sources/AppDelegate.swift` | Menu bar icon and the window under it |
| `Sources/Preview.swift` | Pictures of every state; left out of the real app |
