<p align="center"><img src="docs/images/icon.png" width="88" alt=""></p>
<h1 align="center">Mac Ctrl</h1>
<p align="center">Use your Mac from your phone: see the screen, use the terminal, open your web apps, or just ask in Telegram.</p>
<p align="center"><a href="https://github.com/ani4aniket/mac-control/releases/latest"><b>Download for Mac</b></a> · macOS 14 or later · free and open source</p>
<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.png"><img src="docs/images/panel.png" width="310" alt="The Mac Ctrl panel: your iPhone is connected, with switches for the dashboard, Telegram bot and Keep awake"></picture></p>

> [!WARNING]
> This is an early version. It gives remote control of a whole Mac, has only been used on a few Macs so far, and hasn't had an outside security review. Read [Security](#security) before you install it.

## What it does

- **Screen:** watch the Mac's screen live in your phone's browser, and click and type on it.
- **Terminal:** a real terminal session that keeps running when your phone disconnects.
- **Web apps:** open the sites you're developing on the Mac, privately, on your phone.
- **Workflows (optional):** record a task once on the Mac, then run it from Telegram or the dashboard. No AI is needed.
- **Telegram bot (optional):** screenshots, commands, files and clicks from a chat. It works without an AI. Add Claude, ChatGPT, Gemini or an AI on your own Mac, and you can also ask in plain words.
- **Menu bar app:** tells you whether your phone can reach the Mac and, if not, which button fixes it. Keeps the Mac awake and restarts anything that crashes. An orange dot on its icon means something needs a look, and a red one means nothing can reach this Mac.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/dashboard-dark.png"><img src="docs/images/dashboard.png" width="760" alt="The dashboard in a browser: everything is running, with web apps, services, memory and disk"></picture></p>

## Install

You need a Mac with macOS 14 or later, its administrator password, a phone, and a free [Tailscale](https://tailscale.com) account. Allow about 30 minutes until it opens on your phone, much of it waiting for downloads, and about 15 more for screen control and the terminal.

**[Every step with pictures and fixes](https://ani4aniket.github.io/mac-control/setup.html)**, or in short:

1. Download the disk image from [Releases](https://github.com/ani4aniket/mac-control/releases/latest), open it, and drag **Mac Ctrl** to **Applications**.
2. Open it. macOS will say **“Mac Ctrl” Not Opened**, because it isn't registered with Apple yet. Choose **Done**, not Move to Bin. Then go to **System Settings > Privacy & Security**, scroll down to **Security** and choose **Open Anyway**. The button only shows for about an hour; if it's gone, open the app again.
3. Follow the **Setup guide** that opens. It installs what's needed and ticks off each step. You don't need to type any commands.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/setup-guide-dark.png"><img src="docs/images/setup-guide.png" width="380" alt="The Setup guide, with three of seven steps done and the Tailscale step open"></picture></p>

| Used for | Installed by the guide |
|---|---|
| Running the dashboard and bot | Apple's command line tools |
| Clicking, typing and the terminal | [Homebrew](https://brew.sh), `cliclick`, `tmux` |
| The private connection to your phone | [Tailscale](https://tailscale.com) |
| Asking in plain words (optional) | One of: [Claude Code](https://claude.com/claude-code) with a paid Claude plan, an OpenAI or Google API key, [Ollama](https://ollama.com) on your Mac (free), or another service that works like OpenAI's API |
| Voice control (optional) | [Whisper](https://github.com/ggml-org/whisper.cpp) and its speech model (574 MB) |

### What you'll be asked for

| What | Where it comes from |
|---|---|
| Your Mac's password | Yours. Type it only in windows from Apple or macOS |
| Tailscale account | Free. Use the same one on the Mac and the phone |
| Sign-in code | Made by the app. Also from `/mac` in the bot. Works once, for 5 minutes |
| Login token (spare way in) | Gear menu > **Copy login token**. Keep it in a password manager |
| Bot token (optional) | Send `/newbot` to [@BotFather](https://t.me/BotFather) in Telegram. Your Telegram ID is found for you |
| Claude sign-in or an AI key (optional) | **Choose your AI** in the Setup guide has a button for each |
| Claude token (optional, lasts a year) | **Get a token** in the Setup guide, or `claude setup-token` |

[How to get each one, step by step](https://ani4aniket.github.io/mac-control/setup.html#asked).

On macOS 27.3 and later you can choose which apps and folders Mac Ctrl may use, instead of giving it everything. That's the safer choice.

**Before you travel:** restart the Mac once and check that your phone can still reach it. After any restart, someone has to log in to the Mac before it works again.

## Security

Anyone who can sign in to your dashboard, or to your Telegram account if you use the bot, can control your Mac.

- The dashboard listens only on the Mac itself (`127.0.0.1`). Once Tailscale is connected, Mac Ctrl shares it by itself with devices on your own Tailscale network, over HTTPS. Every device still has to sign in, and it isn't on the public internet. HTTPS puts the Mac's network name in a public list of certificates.
- Signing in takes a token or a 6-character code that works once, for 5 minutes. Five wrong tries lock a device out for 15 minutes.
- **Local network sharing** is an optional switch in the menu bar panel and on the dashboard's Home page, off by default. While it's on, anyone on that Wi-Fi can reach the sign-in page, so use it only on a network you trust. It uses HTTPS with a certificate the Mac makes itself, which your phone warns about, and it works only on the network where you turned it on.
- The bot obeys one Telegram account and ignores everyone else.
- When an AI works from plain words, risky steps such as sending, deleting or buying wait for your approval. The bot decides that, not the AI. No such check is perfect.
- The app asks GitHub every 6 hours whether there is a new version. It sends nothing about you or your Mac beyond what any visit to a website shows. Turn it off in the gear menu > **About Mac Ctrl**: **Look for new versions by itself**.
- If you ask in plain words, your messages, command output and screen contents the AI looks at are sent to the AI you chose. With Ollama they stay on your Mac. API keys are saved only on your Mac, in a file that only your account can read.
- Turn on two-step verification for both Tailscale and Telegram. Never share a sign-in code, login token or bot token.

Found a security problem? See [SECURITY.md](SECURITY.md).

## How it fits together

| Folder | What it is |
|---|---|
| [`mac-app/`](mac-app) | The menu bar app and Setup guide (Swift). It runs the two services below, so they share its permissions. |
| [`mac-control/`](mac-control) | The dashboard (Python, Flask) |
| [`telegram-agent/`](telegram-agent) | The Telegram bot (Python). [All commands](telegram-agent/README.md) |
| `mac-remote.sh` | Start, stop and check the services from a terminal |
| [`docs/`](docs) | The website and setup page |
| [`pictures/`](pictures) | Makes the pictures for the website and this page |

Settings stay on your Mac, in `~/.mac-control` and `~/.tg-agent`.

## For developers

### 1. What you need

- A Mac with macOS 14 or later
- [Xcode](https://developer.apple.com/xcode/) 27.3 or later. Open it once, so it can finish installing
- Git and Python 3, which come with Xcode

For the features that use them: [Homebrew](https://brew.sh) with `tmux` and `cliclick`, [Tailscale](https://tailscale.com), a Telegram bot, and [Claude Code](https://claude.com/claude-code) or another AI. The app's Setup guide installs or sets up each one, so you don't need them to build.

### 2. Get the code

```bash
git clone https://github.com/ani4aniket/mac-control.git
cd mac-control
```

### 3. Make a certificate, once

```bash
./mac-app/dev.sh --cert
```

This puts a certificate called "Mac Ctrl Dev" in your keychain. Without it everything still works, but macOS forgets the app's permissions after every build.

### 4. Build and open it

```bash
./mac-app/dev.sh
```

This installs **Mac Ctrl (dev)** in Applications and opens it. The first time, macOS may ask whether `codesign` may use the certificate: enter your Mac's password and choose **Always Allow**.

Mac Ctrl (dev) is a separate app with its own permissions, so you can keep the released **Mac Ctrl** installed. They share one setup (`~/.mac-control` and `~/.tg-agent`), so opening one closes the other, and changes you make in one show up in both.

### 5. Set it up

Follow the **Setup guide** that opens, or choose it in the gear menu. It's the same one everybody gets, so [every step with pictures](https://ani4aniket.github.io/mac-control/setup.html) applies to you too. Allow the permissions for **Mac Ctrl (dev)**. For the bot, make one of your own with [@BotFather](https://t.me/BotFather): two copies can't share a bot token.

### 6. Change something

```bash
./mac-app/dev.sh --watch
```

Each time you save a file, this builds the app again, updates the installed dashboard and bot, restarts them if they're on, and opens the app. Press Ctrl+C to stop. If a build fails, the last one that worked stays open.

| To change | Edit |
|---|---|
| The menu bar app and Setup guide | `mac-app/Sources/`. [What each file holds](mac-app/README.md#code) |
| The dashboard's pages | `mac-control/static/`. Reload the page to see it |
| What the dashboard can do | `mac-control/app.py` |
| Bot commands and terminal | `telegram-agent/bot.py` |
| How the AI is asked, and which steps need approval | `telegram-agent/chat.py` |
| AIs other than Claude | `telegram-agent/ai.py` |
| The website and setup page | `docs/`. Open the HTML file in a browser |

To see the dashboard with made-up data, without installing anything, run this and open <http://127.0.0.1:8970/?tab=home>:

```bash
P=8970 STATIC=mac-control/static python3 pictures/demo.py
```

### 7. Check it

There are no automated tests yet. Before you send a change:

```bash
python3 -m py_compile mac-control/app.py telegram-agent/bot.py telegram-agent/chat.py
./mac-app/build.sh --preview /tmp/mac-ctrl-pictures
```

The first finds mistakes in the Python code. The second draws every state of the app as a picture, so you can look them over. Then try what you changed in Mac Ctrl (dev), from your phone too if it matters there.

### 8. Make the disk image

```bash
./mac-app/build.sh
```

This makes `mac-app/build/Mac Ctrl <version>.dmg`, for Apple silicon and Intel, and installs nothing. Stop `dev.sh --watch` first, because both use the `build` folder. The build stops if your user name or one of your sign-in values ended up in the app.

For a new release, raise both numbers in `mac-app/Info.plist` first: `CFBundleShortVersionString` is the version people see, and `CFBundleVersion` has to go up for installed copies to update their dashboard and bot. [Signing with an Apple Developer account](mac-app/README.md#build-it).

### When something doesn't work

| Problem | Try |
|---|---|
| Anything in the setup | **Check and fix everything** in the app's gear menu |
| Is everything running? | `./mac-remote.sh status` |
| Restart the dashboard and bot | `./mac-remote.sh restart` |
| What the dashboard says | `tail -f ~/.mac-control/logs/err.log` |
| What the bot says | `tail -f ~/.tg-agent/logs/out.log ~/.tg-agent/logs/err.log` |
| The phone can't open the dashboard | **Fix it** in the app, or **Check again** next to Tailscale. Use the link from **Scan link**, not an address with `:8787` |
| A permission is on, but still listed as missing | **Allow…**, then **It's on already** in the app. It looks again, and clears the switch only if it is an old one |
| macOS asks for the permissions after every build | Run `./mac-app/dev.sh --cert`, build again, and allow them once more |

### Send your change

Fork the repository, make a branch and open a pull request that says what changed and how you tried it. Never commit `.env` files, tokens, sign-in codes or your own addresses.

## Quit or remove it

Gear menu > **Quit…** stops everything, so your phone can't reach the Mac until you open Mac Ctrl on it again. That turns back on what was on.

Gear menu > **About Mac Ctrl** > **Uninstall…**. Your setup is kept unless you tick the box to delete it too. Tailscale, Homebrew and Claude Code stay.

## Help and contributing

Open an [issue](https://github.com/ani4aniket/mac-control/issues) with your macOS version and what you saw. Reports from other Macs, especially Intel ones and older macOS versions, are very welcome. Remove tokens, codes and addresses from screenshots and logs first.

To change the code, start with [For developers](#for-developers).

## License

[MIT](LICENSE). Not affiliated with Apple, Tailscale, Telegram or Anthropic.
