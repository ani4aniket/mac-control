<p align="center"><img src="docs/images/icon.png" width="88" alt=""></p>
<h1 align="center">Mac Ctrl</h1>
<p align="center">Use your Mac from your phone: see the screen, use the terminal, open your web apps, or just ask in Telegram.</p>
<p align="center"><a href="https://github.com/ani4aniket/mac-control/releases/latest"><b>Download for Mac</b></a> · macOS 14 or later · free and open source</p>
<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.png"><img src="docs/images/panel.png" width="310" alt="The Mac Ctrl panel: ready for your iPhone, with switches for the dashboard, Telegram bot and Keep awake"></picture></p>

> [!WARNING]
> This is an early version. It gives remote control of a whole Mac, has only been used on one Mac so far, and hasn't had an outside security review. Read [Security](#security) before you install it.

## What it does

- **Screen:** watch the Mac's screen live in your phone's browser, and click and type on it.
- **Terminal:** a real terminal session that keeps running when your phone disconnects.
- **Web apps:** open the sites you're developing on the Mac, privately, on your phone.
- **Telegram bot (optional):** screenshots, commands, files and clicks from a chat. With Claude Code, you can ask in plain words.
- **Menu bar app:** tells you whether your phone can reach the Mac and, if not, which button fixes it. Keeps the Mac awake and restarts anything that crashes.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/dashboard-dark.png"><img src="docs/images/dashboard.png" width="760" alt="The dashboard in a browser: everything is running, with web apps, services, memory and disk"></picture></p>

## Install

You need a Mac with macOS 14 or later, its administrator password, a phone, and a free [Tailscale](https://tailscale.com) account. Allow about 45 minutes, much of it waiting for downloads.

**[Every step with pictures and fixes](https://ani4aniket.github.io/mac-control/setup.html)**, or in short:

1. Download the disk image from [Releases](https://github.com/ani4aniket/mac-control/releases/latest), open it, and drag **Mac Ctrl** to **Applications**.
2. Open it. macOS will say it can't check the app, because it isn't registered with Apple yet. Choose **Done**, then go to **System Settings > Privacy & Security** and choose **Open Anyway**.
3. Follow the **Setup guide** that opens. It installs what's needed and ticks off each step. You don't need to type any commands.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/setup-guide-dark.png"><img src="docs/images/setup-guide.png" width="380" alt="The Setup guide, with three of ten steps done and the Homebrew step open"></picture></p>

| Used for | Installed by the guide |
|---|---|
| Running the dashboard and bot | Apple's command line tools |
| Clicking, typing and the terminal | [Homebrew](https://brew.sh), `cliclick`, `tmux` |
| The private connection to your phone | [Tailscale](https://tailscale.com) |
| Asking in plain words (optional) | [Claude Code](https://claude.com/claude-code), which needs a paid Claude plan |

### What you'll be asked for

| What | Where it comes from |
|---|---|
| Your Mac's password | Yours. Type it only in windows from Apple or macOS |
| Tailscale account | Free. Use the same one on the Mac and the phone |
| Sign-in code | Made by the app. Also from `/mac` in the bot. Works once, for 5 minutes |
| Login token (spare way in) | Gear menu > **Copy login token**. Keep it in a password manager |
| Bot token (optional) | Send `/newbot` to [@BotFather](https://t.me/BotFather) in Telegram. Your Telegram ID is found for you |
| Claude sign-in (optional) | Your account with a paid plan, in the browser |
| Claude token (optional, lasts a year) | **Get a token** in the Setup guide, or `claude setup-token` |

[How to get each one, step by step](https://ani4aniket.github.io/mac-control/setup.html#asked).

On macOS 27.3 and later you can choose which apps and folders Mac Ctrl may use, instead of giving it everything. That's the safer choice.

**Before you travel:** restart the Mac once and check that your phone can still reach it. After any restart, someone has to log in to the Mac before it works again.

## Security

Anyone who can sign in to your dashboard, or to your Telegram account if you use the bot, can control your Mac.

- The dashboard listens only on the Mac itself (`127.0.0.1`). Tailscale shares it with devices on your own Tailscale network, over HTTPS. It isn't on the public internet.
- Signing in takes a token or a 6-character code that works once, for 5 minutes.
- The bot obeys one Telegram account and ignores everyone else.
- When Claude works from plain words, risky steps such as sending, deleting or buying wait for your approval. The bot decides that, not the AI. No such check is perfect.
- If you use the Claude option, your messages, command output and screen contents it looks at are sent to Claude.
- Turn on two-step verification for both Tailscale and Telegram. Never share a sign-in code, login token or bot token.

Found a security problem? See [SECURITY.md](SECURITY.md).

## How it fits together

| Folder | What it is |
|---|---|
| [`mac-app/`](mac-app) | The menu bar app and Setup guide (Swift). It runs the two services below, so they share its permissions. |
| [`mac-control/`](mac-control) | The dashboard (Python, Flask) |
| [`telegram-agent/`](telegram-agent) | The Telegram bot (Python). [All commands](telegram-agent/README.md) |
| `mac-remote.sh` | Start, stop and check the services from a terminal |
| [`docs/`](docs) | The landing page |

Settings stay on your Mac, in `~/.mac-control` and `~/.tg-agent`.

## Build it yourself

Needs Xcode 27.3 or later.

```bash
git clone https://github.com/ani4aniket/mac-control.git
cd mac-control
./mac-app/build.sh
```

This makes the app and disk image in `mac-app/build/` and changes nothing else. See [mac-app/README.md](mac-app/README.md) for installing your build and signing it.

## Remove it

Gear menu > **Uninstall…**. Your setup is kept unless you tick the box to delete it too. Tailscale, Homebrew and Claude Code stay.

## Help and contributing

Open an [issue](https://github.com/ani4aniket/mac-control/issues) with your macOS version and what you saw. Reports from other Macs, especially Intel ones and older macOS versions, are very welcome. Remove tokens, codes and addresses from screenshots and logs first.

## License

[MIT](LICENSE). Not affiliated with Apple, Tailscale, Telegram or Anthropic.
