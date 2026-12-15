# Mac Control, the menu bar app

Shows whether this Mac can be reached from your phone and, if not, what is wrong and the one button that fixes it.
It also switches the dashboard, the Telegram bot and Keep awake on and off.

## Install it on a Mac

Needs macOS 14 or later. Open the disk image, drag **Mac Control** to **Applications** and open it. If macOS blocks it, go to System Settings, Privacy & Security, and choose **Open Anyway**.

The **Setup guide** then opens by itself (later: gear menu, **Setup guide**). It does the work with a button per step, without Terminal: dashboard, Homebrew and tools, Tailscale, sharing, permissions, the phone, and optionally the Telegram bot and Claude Code.

The services start at login and again if they crash. One you turn off stays off until you turn it on.

## Share it

Run `./build.sh` and send `build/Mac Control <version>.dmg`. It contains the app and `Read me first.txt`, which covers the **Open Anyway** step, setup and removal. The build stops if a sign-in value or your user name ended up in the app.

## Build it

| Command | Result |
|---|---|
| `./build.sh` | App and disk image in `build/`. Changes nothing else. |
| `./build.sh --install` | Also replaces the copy in Applications. Permissions then have to be granted again, at the Mac. |
| `./build.sh --preview <folder>` | Pictures of every state of the panel. |

An Apple Developer account removes both the **Open Anyway** step and the repeated permissions. `build.sh` says which two
settings to use. Build after finishing any change to `mac-control/` or `telegram-agent/`, because copies of both go inside the app.

## Code

| File | Holds |
|---|---|
| `Sources/main.swift` | `--run` (runs a service with this app's permissions) and `--perms`. The services depend on both: don't change how they behave. |
| `Sources/System.swift` | Services, Tailscale, permissions |
| `Sources/Model.swift` | What each state says, and what each control does |
| `Sources/Panel.swift` | The panel |
| `Sources/Guide.swift` | The setup guide: steps, wording, when each is done |
| `Sources/Setup.swift` | What the guide does: official installers, tools, Telegram form, Claude Code |
| `Sources/Folders.swift` | **I chose folders**: accepts chosen folders instead of Full Disk Access (macOS 27.3) |
| `Sources/Apps.swift` | Accepts chosen apps instead of control over every app, and checks one app before a click (macOS 27.3) |
| `Sources/Uninstall.swift` | **Uninstall…** in the gear menu. Everything goes to the Trash; the setup only if asked |
| `Sources/AppDelegate.swift` | Menu bar icon and the window under it |
| `Sources/Preview.swift` | Pictures of every state; left out of the real app |
