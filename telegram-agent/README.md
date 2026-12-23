# tg-agent: control your Mac mini from Telegram

Use Telegram on your iPhone to run the terminal, view and click the screen, open apps and websites, and use the iOS Simulator. It has no open ports: the bot connects out to Telegram, so it works behind any router.

| You want to… | Use | Data used |
|---|---|---|
| Ask for something in plain words | Just type it: "send me the newest PDF in Documents" | A few KB |
| Use the terminal | `/term`, `/t …`, `/tk …`, `/sh …` | A few KB |
| See the screen | `/shot` (or `/shot grid`) | ~80–200 KB per screenshot |
| Click and type on the Mac | `/shot grid` → `/click x y`, `/type`, `/key` | One screenshot per action |
| Watch the screen live | Tailscale + Jump Desktop (section 4) | 3G or better |

## 1. Create the bot (2 minutes)
1. In Telegram, message **@BotFather**, send `/newbot`, and copy the token.
2. Message **@userinfobot** to get your numeric user ID.

## 2. Install on the Mac
```bash
cd telegram-agent
./install.sh                 # first run creates ~/.tg-agent/.env
open -e ~/.tg-agent/.env     # paste token + user ID, set DEFAULT_PROJECT_DIR
./install.sh                 # installs tmux, cliclick, Python deps, then starts the bot
```
- Send `/shot` and `/click` once. When macOS asks, allow **Screen & System Audio Recording** and **Accessibility** for the Python it names (under `~/.tg-agent/venv`). Then restart the bot:
  ```bash
  launchctl kickstart -k gui/$(id -u)/com.local.tg-agent
  ```
- Keep the Mac awake and have it come back after a power cut:
  ```bash
  sudo pmset -a sleep 0 disksleep 0 displaysleep 10 womp 1 autorestart 1
  ```
  Also turn on System Settings → Users & Groups → **Automatically log in**.

## 3. Using it
**Direct chat.** Type what you want in your own words. An AI of your choice works out one step at a time, and the bot runs it and replies.
- Choose Claude, ChatGPT, Gemini, Ollama (on the Mac) or another service that works like OpenAI's API: in the Setup guide, or with `AI_PROVIDER` and that service's key and model in `~/.tg-agent/.env` (see `.env.example`). Which steps need your OK doesn't depend on the AI.
- Claude needs Claude Code signed in on the Mac: run `claude auth login`, or for a longer-lasting sign-in put a token from `claude setup-token` in `~/.tg-agent/.env` as `CLAUDE_CODE_OAUTH_TOKEN`. It uses your Claude plan, and your messages and command output are sent to the AI you chose.
- Only important steps wait for **Run** or **Cancel**: buttons, links and menu items that send, post, share, delete, buy, install, sign in or out, or change access; Return where it could send something; shell commands that do more than look; web addresses that could carry data away; and anything in System Settings, terminals and AI apps. A button without a name also asks, and on a Mac that isn't in English so does any button the bot doesn't know. Other clicks, typing and front pages run straight away, so an unusual button can slip through. Sending an email or message always asks, with a screenshot to check the name and text. The bot decides this (`needs_ok` and `name_is_risky` in `chat.py`), not the AI.
- One message shows each step as it happens, with a small picture of the screen and a **Stop** button. No picture is taken while the Mac is locked or a password is in front.
- Screen control: the AI can look at the screen, click, scroll and type in apps. It gets a numbered list of the window's buttons and text and clicks by number; a screenshot is only taken when the list isn't enough. `axscreen` (built from `axscreen.swift` by `install.sh`) tells the bot the real name of what is under each click. Opening, searching and typing run by themselves; sending, deleting, buying, unknown buttons and sensitive apps ask, with a screenshot. It stays off password boxes, password apps and the lock screen. The list, and any screenshot it takes, goes to Claude.
- **Always allow this** is offered with the question for steps that are safe to repeat. It covers only that exact command in that folder, or that exact button in that app, never sending, deleting, buying, installing or dragging. `/allowed` lists them, and a tap makes one ask again.
- **Right-click, hover and drag:** the agent can open an item's right-click menu and pick from it. Copying, showing and sorting run by themselves; anything else in a menu asks. A drag always asks, with both ends marked in the picture.
- **Voice messages:** speak instead of typing. The Mac turns it into text itself, shows you what it heard, and does what you asked. When it is simply done you see the finished steps and no further message: it only writes back if you asked something, if something didn't work, or if it has a question. Risky steps still ask first. The recording isn't kept. A voice message you forward is only written out, never acted on.
- **Talk on the dashboard:** open Screen and tap the microphone next to **Talk to the agent**. It then stays on until you tap it again, and each thing you say is done when you pause. It shows what it heard and what it is doing, and never speaks. Say "stop" to stop a task. Risky steps show Run and Cancel on the page. Leaving the page turns the microphone off. The recordings go only to your Mac.
- **Whisper:** what turns speech into text. in the Mac app, open the Setup guide, then **Voice control**, and choose **Install Whisper**. From then on only its words are used; macOS just checks whether anyone spoke. Without it, macOS does the listening (macOS 26 or newer, in the Mac's own language). By hand: `brew install whisper-cpp`, and put [ggml-large-v3-turbo-q5_0.bin](https://huggingface.co/ggerganov/whisper.cpp) (574 MB) in `~/Library/Application Support/Mac Ctrl/speech`.
- **Finds its way in any app:** the bot reads what is in the menu bar without opening the menus, and remembers what was in a menu button (such as a 3-dot menu) once it has opened it. That is kept on the Mac in `menus.json`, and the names go to your AI like the rest of the screen list. Menus on websites aren't remembered.
- **Tips about apps:** say "remember that in Notes, Delete All is in the 3-dot menu" and tap **Save**. The AI gets the tip whenever that app is in front. Say "everywhere" for how you like things done. `/tips` lists them and forgets them. Tips that come with the bot are in `tips.py`; additions are welcome.
- **Workflows:** send `/record` (or choose **Record** on the **Tools** tab in Mac Ctrl), do a task once on the Mac, tap **Stop** and give it a name. Then send `run <name>`, or tap it in `/workflows`. Mac Ctrl's **Tools** tab shows the 3 most recent ones, and the dashboard's **Tools** page shows them all with their steps. No AI is needed. Each step also keeps the window or web page it was in, what was next to it, and a picture of only the app you used, with a ring where you clicked. All of it stays on your Mac in `~/.tg-agent` until you delete the workflow. Only if a workflow gets stuck and you tap **Let the AI finish it**, the steps and that step's picture go to the AI you chose. Password boxes and password apps are left out; anything secret shown or typed elsewhere is not.
  - It finds buttons by name, so it still works after a window has moved. If something isn't there after 15 seconds it stops, tells you which step, and offers to let the AI finish.
  - Steps that send, delete or buy ask first, as always. It never types into another app than the one you recorded.
  - What you type is saved as it is in `~/.tg-agent/workflows.json`, readable only by your Mac user, so don't type secrets while recording. Password boxes are never recorded: when it gets to one, it waits for you to fill it in.
  - To run one at a set time, ask for a saved task: "every weekday at 9, run Morning report". That does use the AI.
- **Saved tasks:** "every morning at 9, tell me my unread Slack messages" or "remind me tomorrow at 5 to call mum". You approve the time and the words once. Risky steps still ask when it runs. `/tasks` lists them with buttons to run, pause or delete. If the Mac was off, a task still runs up to an hour late; after that you get a message that it was missed.
- Claude Code stays open between steps and closes after 10 minutes without one, so each step is about a second faster.
- `/menu` shows tap buttons for common things. `/mac` gives the Mac Ctrl link and, on a tap, a 6-character sign-in code that works once, for 5 minutes. The AI never sees it.
- Choose the AI and its model in the dashboard: Services → Telegram agent → Settings. It applies from your next message.
- `/stop` cancels the job and `/new` forgets the conversation, which also happens after an hour of silence.

`/help` gives examples. `/help all` lists the manual commands below, which work without an AI.

**Terminal.** This is a shared tmux session called `main`:
```
/cd ~/Documents/my-project          → folder for /sh and a new terminal
/term                 → opens the terminal and shows the screen
/t npm test           → types it and presses Enter
/tk C-c   /tk Escape   /tk Up   /tk y
/sh git status        → one-off command, outside the terminal
```
It's the same session you see in Termius or Terminal: run `tmux new -A -s main` there to pick it up. To use Claude Code, start it like any other program with `/t claude`.

When you close the last terminal, it stays closed. Only `/term` and `/term new` open one; `/term list` says 0 until then.

**Screen and mouse:**
```
/shot grid        → screenshot with numbered lines every 100 px
/click 640 380    /click 640 380 2   /click 640 380 r   /type hello   /key cmd+t   /key return
/open github.com  /open Xcode       /file ~/Desktop/report.pdf
```
You can also send a photo, sound file or other file: it's saved to `~/Downloads/telegram-inbox`.

**Simulator:**
```
/sim list   /sim boot iPhone 17 Pro   /sim shot   /sim url myapp://home
/sim launch com.example.app   /sim dark
```
To tap inside the Simulator, use `/shot grid` and then `/click` on the Simulator window.

## 4. Live screen and terminal from the iPhone
Use the **Mac Ctrl** dashboard (see `../mac-control`), opened in Safari over Tailscale. No extra apps are needed.
- **Screen** tab: a new picture of the Mac's screen every 2 seconds. Turn on **Control the Mac** for a live picture and a trackpad (move, click, right-click, scroll, drag), typing and keys. Turning it off ends the screen sharing.
- **Terminal** tab: the same `main` terminal session this bot uses, live, with a type box and key buttons.
- On the Mac itself, you can attach to the same session with `tmux attach -t main`. Press Ctrl+b, then d, to leave without stopping it.

## Security
- Only `TELEGRAM_OWNER_ID` is obeyed; messages from anyone else are ignored.
- Protect your Telegram account: turn on Settings → Privacy → **Two-Step Verification** and a passcode lock. Anyone who gets into that account controls the Mac.
- Commands sent while the Mac was offline are dropped, not replayed later.
- Logs are in `~/.tg-agent/logs/`. To stop the bot:
  ```bash
  launchctl bootout gui/$(id -u)/com.local.tg-agent
  ```
