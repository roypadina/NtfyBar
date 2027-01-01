<div align="center">

<img src="docs/AppIcon-1024.png" width="140" alt="NtfyBar icon">

# NtfyBar

**A native macOS menu-bar client for [ntfy](https://ntfy.sh) — notifications, popups that don't get missed, rules, commands and sandboxed plugins, for ntfy.sh or your own server.**

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](Package.swift)
[![CI](https://github.com/roypadina/NtfyBar/actions/workflows/ci.yml/badge.svg)](https://github.com/roypadina/NtfyBar/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/roypadina/NtfyBar)](https://github.com/roypadina/NtfyBar/releases)
[![Homebrew](https://img.shields.io/badge/Homebrew-roypadina%2Ftap-FBB040?logo=homebrew&logoColor=white)](#install)
[![Website](https://img.shields.io/badge/website-apps.roypadina-2F62E6)](https://apps.roypadina.synology.me/apps/ntfybar/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Ko-fi](https://img.shields.io/badge/Ko--fi-support-F16061?logo=ko-fi&logoColor=white)](https://ko-fi.com/roypadina)
[![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)](CONTRIBUTING.md)

```bash
brew install --cask roypadina/tap/ntfybar
```

<br>

<img src="docs/demo.gif" alt="NtfyBar in action: a curl command sends an urgent message, a popup appears and stays until you copy or dismiss it, and a click on the bell opens a panel of recent messages, where one opens in place." width="720">

<img src="docs/screenshots/popup.png" width="520" alt="An NtfyBar popup: urgent priority, title, markdown text and buttons">

</div>

ntfy lets any script, server or service send you a push notification with one HTTP request.
NtfyBar puts those messages on your Mac: it subscribes to your topics, keeps a searchable history,
and lets each topic decide what happens — a normal notification, a popup that stays until you act,
a copy to the clipboard, a shell command, or rules and plugins.

## Features

- **Topics on ntfy.sh or your own server** — several servers, with username/password or access-token sign-in. Live streaming with automatic reconnect; messages sent while your Mac was asleep or offline are fetched; those from the last 5 minutes are handled as usual, older ones are summed up in one notification instead of a flood.
- **Per topic, one plan by priority:** nothing, a macOS notification, NtfyBar's popup or a plugin card, how long it stays, which sound — plus copy to clipboard, download attachments to a folder you choose (and copy the file, e.g. a shared photo; popup buttons Copy file · Download · Open folder; a downloaded picture shows in its popup), run your own shell command.
- **Popups that don't get missed** — four styles, picked per priority (Settings › General › Popup style, with Preview): **Thread** gathers min, low and default messages in one panel of chat bubbles, grouped by topic; **Hairline** cards pop up on their own for high and urgent ones; **Capsule** and **Island** stay small until you point at them. Several popups at once arrive as one group, a row each, so nothing moves or piles up. Popups float above your windows (optionally above full-screen apps) without stealing focus, show priority as colour *and* icon *and* word, render markdown, and carry the message's own action buttons (open a link, send an HTTP request). Urgent ones can stay until you dismiss them (Close the popup after: Stays).
- **Copy for Agent** in received-message popups and menus copies a prompt to paste into an agent session you already have open.
- **Rules** — exceptions to a plan: when a message matches (priority, text, regex, tags, JSON, …) also or instead do something (popup, copy, open a URL, run a command or Shortcut, publish a reply, play a sound). Edit them in Settings or in `rules.json`.
- **Plugins** — JavaScript conditions, actions and popups in a sandbox with permissions you approve one by one ([marketplace](https://github.com/roypadina/NtfyBar-Plugins)).
- **Global shortcuts per topic** — copy the topic's newest message from anywhere (e.g. ⌃⌥⇧⌘S for the latest SMS), or run your command on it and copy what it prints (e.g. just the 2FA code).
- **Recent messages under the bell** — click it for a panel with the newest messages by day; copy, mark read, mute the topic or delete right there, open one in place with its links and buttons, filter by topic, unread or words, and choose which topics it lists. Right-click for the menu.
- **History** — every message, searchable, per topic, with read/unread and everything that happened to it: shown, snoozed, closed by itself, what you clicked, or why it was not shown. NtfyBar's own notices are there too.
- **Calm by design** — flood guard (a burst of messages becomes one notice and one counting popup), pause for 15 min / 1 h / until resumed, quiet hours for anything NtfyBar sends.
- **English and Simplified Chinese (简体中文)** — it follows the language of your Mac, or the one you choose for NtfyBar in System Settings › General › Language & Region › Applications. The Chinese is machine translated and not yet checked by a native speaker: [corrections are welcome](https://github.com/roypadina/NtfyBar/issues). Texts made by plugins stay in the plugin's language.
- **Private** — no account; your topics, messages and rules stay on your Mac. Besides your ntfy servers it sends one anonymous usage report a day (you can turn it off, see [Privacy](#privacy)) and a bug report or feature request when you send one. NtfyBar asks once (on its second launch) whether to check for updates automatically; you can change that in Settings. Checks download the release feed from GitHub without sending usage data.

<p align="center">
  <img src="docs/screenshots/panel.png" width="400" alt="The bell's panel: three unread messages, filters for unread and topic, and today's messages, each with Copy, Mark Read and more">
</p>

<p align="center">
  <img src="docs/screenshots/settings-topics.png" width="620" alt="Settings: the pages in a sidebar, the list of topics, and what happens when a message arrives on the chosen one">
</p>

<p align="center">
  <img src="docs/screenshots/history.png" width="400" alt="History window">
</p>

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon and Intel (universal app)
- An ntfy topic — on [ntfy.sh](https://ntfy.sh) (free, no account) or a [self-hosted](https://docs.ntfy.sh/install/) server

## Install

### Homebrew

```sh
brew install --cask roypadina/tap/ntfybar
```

NtfyBar is signed with my own certificate, not notarized by Apple, so macOS may block the first launch. Open
**System Settings → Privacy & Security**, scroll down and click **Open Anyway** (right-click → Open no longer works on
macOS 15 and later), or run once:

```sh
xattr -dr com.apple.quarantine "/Applications/NtfyBar.app"
```

### Updating

In Settings → About → Updates, choose when a pop-up tells you about a new version: **When it is out**, **Once a week** or **Never**. A new version always shows in Settings and the menu. Turn off **Check for new versions every day** to stop the checks. **Check for Updates…** checks now. An in-app update needs no `xattr` step. Homebrew users can also run
`brew upgrade --cask ntfybar`.

### Build from source

Needs Xcode 16 or later (Swift 6).

```sh
git clone https://github.com/roypadina/NtfyBar.git
cd NtfyBar
swift test
Scripts/package_app.sh          # builds dist/NtfyBar.app
```

Move `dist/NtfyBar.app` to `/Applications` and open it from there. More in the
[wiki](https://github.com/roypadina/NtfyBar/wiki/Building-from-source).

## Usage

1. Click the bell in the menu bar → **Settings**, then **Topics › +**.
2. Give the topic a label, pick the server and enter the topic name — the same one you use in the
   ntfy phone app or in your scripts. **Random** makes an unguessable one.
3. Set the plan: what you see, how long a popup stays and which sound; switch on **Handle important messages
   differently** for priority 4 and up. Then **Save** and
   **Send Test Message** (it shows on your other devices; here it is only listed as sent).
4. Send yourself something:

   ```sh
   curl -H "Title: Backup done" -H "Tags: white_check_mark" -d "3.1 GB, no errors" ntfy.sh/<your topic>
   ```

Settings live in `~/Library/Application Support/NtfyBar/config.json` and `rules.json`; edits to them (by hand, a script or an agent) apply within 2 seconds, no restart — keep each existing topic's `id`.
An edit you have not saved in the Settings window is back after a quit; **Discard Edit** drops it.
`loginFor` binds a server's saved login to its scheme, host and port. When you change a server's address by hand and want to keep the same login, set `loginFor` to the new origin too (for example, `https://ntfy.example:443`); with a new login, remove it.
Since 1.4 a topic's plan is `alerts` (keys `"1"`…`"5"`, each `{"show": "nothing|notification|popup|both", "timeoutSec": 0 = stays, "sound": "Basso"}`)
plus `popup` (`level`, `position`, `showCopy`, `showOpen`, optional plugin `card`). A topic written with the 1.3 keys
(`notify`, `popup.enabled`, …) and no `alerts` still works: NtfyBar expands it on load and writes the new shape on the
next save. The first 1.4 launch folds priority-only rules into topic plans and keeps the old files as
`config.pre-1.4.json` and `rules.pre-1.4.json` (restore them to go back to 1.3).

The first time you open NtfyBar, a **Welcome** window says where the bell is, how to add a topic and offers
**Open at Login** (off until you switch it on; reopen the window from **Settings › About › Welcome Guide…**).
Opening NtfyBar again while it runs (from Applications or Raycast) opens Settings, so a bell hidden by the notch or a full
menu bar is no dead end.
New to NtfyBar? **NtfyBar Guide** in the bell's menu (right-click the bell; also in About and Settings › General) opens a short tour. After an
update with new features, a short What's New window shows them once.

**Click the bell** for your recent messages, newest first (the number next to the bell counts unread ones). Click a message
to open it in place, or use the buttons on its card: the message's own, **Copy**, **Mark Read** and **…** for the rest (also a right click):
copy the title or link, mark older ones read, show its popup again, open it in History, mute its topic, delete it. The chips show unread messages
only or one topic, the field searches titles, messages, topics and file names, and **Mark All Read** beside it is for what the filter shows. Marking several and deleting
can be undone for ten seconds.

An open message lists **What happened to it**, in the panel and in History: shown as a pop-up or sent to Notification Center, snoozed, dismissed or closed by itself, what you clicked, whether its command ran, or why it was not shown
(a muted topic, a pause, many messages at once or a Mac that was away). A closed row says the outcome in one line. NtfyBar's own notices, such as saved files or a server that refuses the sign-in, stand between the messages as **From NtfyBar**, with their buttons.
**Snooze** works there too. A button that sends a web request for the sender works only on a pop-up that is on screen; the lists show **Show Pop-up** instead. Steps are kept from this version on and go when their message goes.

**Settings › General › Topics in the panel** picks the topics it lists and the bell counts (`"inPanel": false` on a topic in `config.json`). A pause or a lost connection shows at the top.
Keys: ↑ ↓ move, Space opens or closes a message, Return opens its link (or the message when it has none), C copies it, R marks it read or unread, Delete deletes it, ⌘Z undoes, ⌘F searches, Escape closes the panel.

Messages you sent from this Mac have a paper plane and say "sent from here"; they never count as unread.

A **muted** topic (its message's menu, or **Settings › Topics › Mute for a while**) shows no notifications or popups and plays no sound; its messages are still stored, copied and handed to its command (`mutedUntil` in `config.json`).

**Right-click or Control-click the bell** for the menu. To have it the other way round, choose **Settings › General › Clicking the bell opens › Menu**
(or `"bellOpens": "menu"` in `config.json`).

The menu shows the connection state, your last messages (**Recent** starts with
**Copy Latest Message** and **Open Latest Link**; each message below has **Copy** and **Open**), **Publish…**, **Mark All Read**,
**Dismiss All Popups**, **Pause Notifications**, **History…** and **Open Downloads**. While notifications are paused the bell is crossed out.
Removing a rule or a server, or uninstalling a plugin, asks first.

### Publish

- **Send clipboard to this topic** (a per-topic shortcut, see [Shortcuts](#shortcuts)) sends what you
  copied: copied files (one message each, up to 20), else a copied picture as `clip.png`, else the text.
- **Publish…** opens a window: topic, title, extra tags, priority, a message and files (**Add…** or
  drop them from Finder onto the window, not the Message box). The message goes first, then each file as its own message. If a send fails midway, the status
  says how many went out, and what is missing stays in the window: sending again sends only the rest. A message you
  have not sent is back after a quit or an update.
- **From Finder:** right-click files and choose **Send with NtfyBar** (under **Services**). Publish opens with the files;
  nothing goes out before you click **Send**. Not there? Switch it on in System Settings › Keyboard › Keyboard Shortcuts… ›
  Services › Files and Folders.
- **From Terminal:** `ntfybar --send notes.txt photo.png` opens Publish. `ntfybar --topic Notes --send notes.txt`
  sends immediately only if you opened that topic for commands. Use its ID or label. For a topic without send
  permission, the command opens Publish for review and exits 1. This file shortcut can start NtfyBar in the background.
  See [Command line](#command-line) for setup and exit codes.
- Text up to 4,000 bytes is a normal message, and up to 2,000 bytes it also gets a **Copy** button in
  the ntfy phone app. Longer text is sent byte-exact as the file `clip.txt`. Files over 100 MB are
  refused before upload.
- Every message is tagged with the sender tag `ntfybar-mac` first, then your tags; the title defaults
  to the Mac's name. Change both in **Settings › General › Sending**.
- NtfyBar runs nothing for its own messages when they come back on a topic it subscribes to; they show as sent. A topic your
  server lets you only read answers "not allowed on this topic".
- Receiving long text: on a topic set to copy or download, a `clip.txt` or `attachment.txt` (plain
  text up to 1 MB — how long text arrives from NtfyBar or the ntfy app) is copied and shown as text,
  not as a file. Any other `.txt` stays a file.

### Command line

Open **Settings › General › Command line** to see whether `ntfybar` is linked to this copy of the app. If it
is missing, copy the line there and run it in Terminal. NtfyBar uses the first writable directory in
`/opt/homebrew/bin` and `/usr/local/bin`. For example, if you can write to the Homebrew directory:

```sh
ln -sf "/Applications/NtfyBar.app/Contents/MacOS/NtfyBar" /opt/homebrew/bin/ntfybar
```

If neither directory is writable, use:

```sh
sudo mkdir -p /usr/local/bin && sudo ln -sf "/Applications/NtfyBar.app/Contents/MacOS/NtfyBar" /usr/local/bin/ntfybar
```

You can also call the program inside the app bundle directly. Run `ntfybar --help` for the full list.

```sh
ntfybar status --json
ntfybar settings set bellOpens panel
ntfybar topics mute Notes --for 2h
ntfybar messages list --topic Notes --limit 10 --json
ntfybar compose --topic Notes --text "Draft for review"
```

Use an ID, an ID prefix of at least four characters, or a label for a topic. Status and saved settings can be
read with the app closed. Commands that need it return exit 3 when it is closed. Exit 0 means done, 1 means
refused or failed, and 2 means wrong usage. Command output goes to stdout and reasons go to stderr.

Only you can grant permission to read or send messages in **Settings › Topics › Command line**. In **Settings ›
General › Command line**, you can allow protected changes such as shortening history or silencing alerts. Only
you can change a topic's private name, server or command, change a server's address, sign out, or remove topics
and servers in Settings. Use **Settings › Rules** to enable rules with steps that run, open or send something
or with a regular expression, and **Settings › Plugins** to install plugins or grant consent and permissions. Only you can turn on usage data in
**Settings › General**, clear **History**, and press **Send** on a draft in **Publish**.

A program that runs as you can still read and change NtfyBar's files itself.

### Popup styles

Drag a pop-up to move it. Use **Snooze** to see an unread message again in 15 minutes, 1 hour or 4 hours.

Settings › General › Popup style picks a style for each priority; **Preview** shows a sample and
**Restore Defaults** brings back the default: min, low and default messages join the **Thread**, high and
urgent ones pop up alone as a **Hairline** card. The Thread is one panel for every topic, newest first; its ×
dismisses all of them. **Capsule** (a pill with topic, time and title) and **Island** (a small tab under the menu bar) open
when you point at or click them. Popups without a priority, like a plugin's, follow their colour: warning
counts as High, critical as Urgent.

<p align="center"><img src="docs/screenshots/thread.png" width="520" alt="The Thread: a home and a nas-backup topic in one panel, each message a chat bubble with its time, text, attachment and buttons"></p>

When several popups would be on screen together, they arrive as **one group**, for every topic, where the
first popup appeared: a single panel that says how many messages it holds, one row per message, newest first, at most five rows plus **+N more** (opens
History). Click a row to open its message and buttons; urgent rows start open. Thread bubbles sit below the
rows. **Dismiss All** in the header dismisses everything (also the rows under **+N more**), and every row has its own ✕ that works without opening it. The panel keeps its place and only grows downward, so popups never move
each other. **Messages in a group** (Settings › General › Popup style) switches between **Click to expand**
and **Always expanded**. A single popup still shows in its own style.

<p align="center"><img src="docs/screenshots/group.png" width="520" alt="A group of three messages, newest first: Dismiss All in the header, a ✕ on every row, an urgent row and a high row open with their text and buttons, and a closed high row"></p>

Popups have no keyboard shortcuts: use their buttons, or **Dismiss All Popups** in the bell's menu.
Buttons that come from the message itself show ↗ (opens a link) or ⇄ (sends a request) and their target
when you hover.

### Commands

A topic (or a rule) can run a shell command with `/bin/zsh` in your home folder. The message is
never pasted into the command — it arrives in environment variables and on stdin:

| Variable | Contains |
|---|---|
| `NTFY_MESSAGE`, `NTFY_TITLE` | message text and title |
| `NTFY_PRIORITY`, `NTFY_TAGS`, `NTFY_CLICK` | priority 1–5, comma-separated tags, click URL |
| `NTFY_ID`, `NTFY_TIME`, `NTFY_JSON` | message id, unix time, the full message JSON |
| `NTFY_TOPIC`, `NTFY_TOPIC_LABEL` | the topic name and your label |

```sh
say "$NTFY_TITLE"                                  # speak the title
jq -r .message <<< "$NTFY_JSON" >> ~/ntfy.log      # append the text to a log
```

Always quote the variables, and never paste them into code that another interpreter runs
(`eval`, `sh -c "…$NTFY_MESSAGE…"`, `osascript -e "…"`) — anyone who can post to your topic
controls that text. Commands time out after 30 s by default and run one at a time per topic.

### Shortcuts

Each topic can have three global shortcuts (**Settings › Topics › Shortcuts**; click, press the keys, x clears).
They work in any app and need no Accessibility permission:

- **Copy latest message** copies the topic's newest message (its title when the text is empty). A
  notification says `Copied: <title>` — never the text, which may be a code.
- **Run command on latest message** runs your command like a topic command above (stdin, `NTFY_*`
  variables, `/bin/zsh`, 60 s limit). If it exits 0 and prints something, that output (trimmed) is
  copied and the notification shows only its length (it may be a code); otherwise it says "No code found" or the
  first line of the command's error output. Example: `grep -oE '[0-9]{4,8}' | head -n1`.
- **Send clipboard to this topic** publishes the clipboard to the topic — files (one message each), else a
  picture, else text (see [Publish](#publish)).

In `config.json` a topic stores them as text — modifiers, then one key, joined by `+`:

```json
"copyLatestHotkey": "ctrl+opt+shift+cmd+s",
"runLatestHotkey": "ctrl+opt+shift+cmd+c",
"sendClipboardHotkey": "ctrl+opt+shift+cmd+v",
"runLatestCommand": "grep -oE '[0-9]{4,8}' | head -n1"
```

Modifiers: `ctrl`, `opt`, `shift`, `cmd` (any order, at least one of `ctrl`, `opt` or `cmd`). Keys: `a`–`z`,
`0`–`9`, `f1`–`f20`, `space` — by position on a US keyboard. A shortcut another topic (or another shortcut of the same topic) already uses, or one
NtfyBar can't read, shows an error in the topic editor; disabled topics register none.

### Rules and plugins

**Each topic has one plan.** For every ntfy priority — Urgent, High, Default, Low, Min — the plan says what you see
(nothing, a macOS notification, NtfyBar's popup or a plugin card), how long a popup stays and which sound plays. Below
that, the plan can also copy the message, download attachments or run a command. **Rules are exceptions** to a plan:
"when a message matches *this*, also do *that* — or do *that* instead". **Plugins** add cards, conditions and actions
you can pick in a plan or in a rule.

**Settings › Rules** (or `rules.json`) — every enabled rule whose conditions match runs, top to bottom. A rule can
be limited to some topics and either adds its actions to the topic's plan (**Also**) or replaces the plan for that
message (**Instead**). **Settings › Plugins** adds conditions and actions from plugins; see [Plugins](#plugins).

**Run command** (`builtin.runCommand`) can also use what the command prints (exit 0 and non-empty output, trimmed).
All optional; without them it just runs, as before:

| Param | Does |
|---|---|
| `copyOutput` | `true` = put the output on the clipboard |
| `outputTitle`, `outputBody` | a notification when it printed something; `{output}` is the output, plus the usual `{title}`, `{message}`, `{topicLabel}`, … |
| `emptyTitle`, `emptyBody` | a notification instead when it exits non-zero, times out or prints nothing; both empty = silent |

Placeholders are filled in once, so a message that contains `{output}` stays as it is. Example — an SMS topic: a
message with 4–8 digits runs an extractor (`~/Scripts/sms-code` reads the message on stdin, prints the code, exits 1
when there is none) **instead of** the plan; a code is copied and announced in one notification, otherwise the SMS
shows as usual. Messages without digits don't match and get the topic's plan (a notification).

```json
{
  "name": "SMS code to clipboard",
  "topicIds": ["<the SMS topic's id from config.json>"],
  "conditions": [{ "providerId": "builtin.messageRegex", "params": { "pattern": "\\d{4,8}" } }],
  "skipTopicDefaults": true,
  "actions": [{
    "providerId": "builtin.runCommand",
    "params": {
      "command": "~/Scripts/sms-code",
      "notifyOnFailure": false,
      "copyOutput": true,
      "outputTitle": "Code {output} copied",
      "outputBody": "{message}",
      "emptyTitle": "{title}",
      "emptyBody": "{message}"
    }
  }]
}
```

`notifyOnFailure: false` because exit 1 means "no code" here, not an error. A rule needs at least one condition.

## Plugins

Plugins are small JavaScript packages from the [NtfyBar-Plugins](https://github.com/roypadina/NtfyBar-Plugins)
marketplace, another marketplace you add, or a local folder. These ship with NtfyBar (off until you
enable them in Settings › Plugins, then use them in a rule). Cards (Alert Card, ACK Button, the JSON Fields table,
Reply Buttons from the marketplace) can be a topic's popup style or a rule action:

| Plugin | What it adds |
|---|---|
| **Alert Card** | A big card with **Acknowledge** and **Snooze N min** (the alert comes back later, even if NtfyBar was quit), optional auto-dismiss, position and "over full-screen apps" of your choice, and a "3rd time today" badge. |
| **Repeat & Burst** | Conditions "not seen recently" (calm a flapping alert: only the first of a series) and "burst" (≥ N messages in M minutes). |
| **Extract** | Copy the part of a message a regex matches (a login code, an IP), or open it in a link template (a PR number → its page). |
| **JSON Fields** | Match JSON messages by a field's value or by a change since the previous message; show a JSON message as a table. |
| **ACK Button** | A popup whose ACK button replies to the sender's topic. |

More in the marketplace, e.g. **Time Window** (only between 09:00–18:00 on weekdays) and **Reply
Buttons** (up to three buttons that each send a reply — two-way home automation).

A plugin sees only the message that triggered it (of its buttons, the label and link) — never your settings; topic names and server
addresses are hidden from it (best-effort, see Privacy) — and can only do what its permissions allow, after you agreed. Each permission can be
switched off later. Marketplace installs are checked file by file against published SHA-256
checksums before anything is written. Plugins can **never** run commands, use the network, read
your clipboard or files, change settings or subscribe to topics. Write your own:
[authoring guide](https://github.com/roypadina/NtfyBar-Plugins/blob/main/docs/authoring.md).

<p align="center"><img src="docs/screenshots/consent.png" width="420" alt="Consent sheet listing a plugin's permissions and reasons"></p>

## Permissions

- **Notifications** — asked on first launch. Turn on or off in System Settings › Notifications › NtfyBar.
- **Local network** — macOS asks the first time you use a server on your home network.

NtfyBar needs no Accessibility, Full Disk or other special access.

## Limitations

- Not notarized (self-signed): see the first-launch note under [Install](#homebrew).
- Attachments are shown as a link until they are downloaded (by a click or by the topic's plan); only downloaded pictures show in a popup.
- ntfy's Android `broadcast` actions don't apply on a Mac and are hidden.
- A command that starts background processes: on timeout NtfyBar stops the shell, not its children.
- Messages are kept up to the server's cache window (12 h on ntfy.sh); NtfyBar can only catch up on what the server still has.

## Privacy

- **Local only.** Settings live in `~/Library/Application Support/NtfyBar/` (folder readable only by you, files mode 600): `config.json` (topics, servers and their credentials), `rules.json`, `state.json`, `history.sqlite` (the messages and what happened to each), `notices.jsonl` (NtfyBar's own notices: what kind each was, the topic's label and what you did; never a message's text, a file's name, an address or a topic name) and, after a quit with unsent or unsaved work, `drafts.json` (never a password or token you had not saved). A bug report you have not sent stays in the app's preferences until you send or clear it. A damaged history is kept beside the new one as `history.corrupt-….sqlite`. Messages and drafts are stored **unencrypted** there. **Show Log** in Settings writes what NtfyBar did since it started to `~/Library/Logs/NtfyBar/NtfyBar.log`, without topic names or message text, only when you click it.
- **Topics are passwords.** On a public server anyone who knows a topic name can read and post to it. Use long random names (Settings has a **Random** button), and see the [ntfy docs](https://docs.ntfy.sh/publish/#message-caching) — ntfy.sh keeps messages for up to 12 hours.
- **Network.** NtfyBar connects to the servers you configure, to plugin marketplaces when you press Refresh or Install, to GitHub for update checks when automatic checks are on or you press **Check for Updates…**, to the relay below for the daily usage report, and to the same relay when you send a bug report or feature request.
- **Usage data (on by default).** See below.
- Topic names appear only in the topic editor and the config file; menus, popups, logs and plugins see your labels.
- Plugins: see [Plugins](#plugins) for what they can and can't do. Hiding topic names and server addresses from plugins is best-effort (text replacement — a sender who encodes them defeats it), and a plugin allowed to open links can send message text to a website in the URL. Grant permissions only to plugins you trust.

## Roadmap

Ideas, not promises: HTML popups for plugins (in a locked-down web view), a `network` permission
limited to listed hosts, credentials in the Keychain, a schedule for popups,
WebSocket transport. [Open an issue](https://github.com/roypadina/NtfyBar/issues) to vote or suggest.

## Uninstall

```sh
brew uninstall --cask ntfybar
```

Then remove its data if you like: `~/Library/Application Support/NtfyBar/`
(`brew uninstall --zap --cask ntfybar` does this for you). If you turned on **Open at Login**,
switch it off first in Settings › General.

## Feature requests and contributions

The quickest way is from the app: **Report a Bug…** or **Request a Feature…** in the NtfyBar menu. No GitHub account needed; your report becomes a public GitHub issue, so leave out anything private.

Or on GitHub: have an idea for NtfyBar? [Request a feature](https://github.com/roypadina/NtfyBar/issues/new?template=feature_request.yml) and say what you're trying to do; that matters more than the exact feature. Found a bug? [Report it](https://github.com/roypadina/NtfyBar/issues/new?template=bug_report.yml).

Code is welcome too: small, focused pull requests, and an issue first for anything bigger. See [CONTRIBUTING.md](CONTRIBUTING.md).

Tipped on [Ko-fi](https://ko-fi.com/roypadina)? Add your Ko-fi name to the request and it goes to the front of my queue. It's a thank-you, not a purchase: no promise on what ships or when.

## Usage data and reports

**Usage data (on by default).** Once a day NtfyBar sends one anonymous report, so I can see which versions and features are used and what to fix next. The report never holds your topics, servers, labels, messages, rules or anything that identifies you. It holds:

- a random ID made on your Mac (not tied to you, your Mac or your Apple ID), the day, the app version and build, the macOS major version (for example 27), Apple Silicon or Intel, and your language;
- how long ago NtfyBar was installed, in ranges (0, 1, 2–7, 8–30, 31–90, 91+ days);
- which of my other apps are installed on this Mac: only their names, checked against a fixed list of my apps (for example MeetAlert or PullPing);
- which features are on: booleans, choices and count ranges (0, 1–2, 3–5, 6–10, 11+), how many topics (and how many are on), servers, rules and plugins you have; whether a server is self-hosted or needs a login; whether any topic runs a command, copies to the clipboard, downloads attachments, catches up on missed messages or has a shortcut (and how many shortcuts); whether quiet hours are on and their highest priority; whether notifications are paused; whether clicking the bell opens the panel or the menu; whether any topic is muted or left out of the panel; whether you chose your own download folder (never which one); whether groups are always expanded; open at login; whether macOS notifications are allowed; the popup style per priority; per-topic choices summed up as "any topic" (custom or important-message plans, popups, silent topics, sounds, popups that stay open, popup position and level, popup buttons hidden, plugin cards, attachment copy, command time limit and failure alert, a latest-message command, each shortcut kind, custom retention); default or changed quiet-hours times and publish settings; whether protected command settings are allowed and whether any topic allows commands to read or send; how many rules are on; how many plugins are off, plugin folders and whether you added a marketplace ([the full list](Sources/NtfyBarApp/FeedbackWiring.swift), `UsageSettings.snapshot`);
- how NtfyBar was installed (Homebrew, downloaded into Applications, or elsewhere; found from Homebrew's folder names and links, no file is read) and its update settings (automatic checks on, off or not asked yet, automatic install on/off, whether you skipped a version);
- counts since the last report: launches, launches after a run that did not quit normally (a crash, force quit or power loss), Settings, the Guide and What's New opened by you, notifications and popups shown, popup and notification buttons used, messages you published, commands answered, shortcuts pressed, and which button you chose on the feedback and Ko-fi cards.

The complete list of fields is one function: `UsageData.report` in [UsageData.swift](Sources/NtfyBarApp/UsageData.swift). The report goes through a small relay I run on Cloudflare to [TelemetryDeck](https://telemetrydeck.com) (EU-hosted, built for privacy). Neither stores your IP address. The relay also keeps each report in its own database. The first report waits at least 24 hours after you install or update to a version that has the switch.

**Turn it off:** In Welcome, in Settings → General → Usage Data, or `defaults write com.padina.ntfybar usageDataEnabled -bool false`. Off deletes the random ID and any counts not yet sent, and nothing more is sent.

**Bug reports and feature requests** you send from the app go through the same relay, which forwards them as public GitHub issues. They hold what you type and, ticked by default (untick to leave them out), the app and Mac details shown under the checkbox: app and macOS version, Apple Silicon or Intel, whether macOS notifications are allowed, how many topics you have (and how many are on) and whether notifications are paused. Source builds (without the release relay) open GitHub in your browser instead and send nothing.

## More Mac apps by Roy

Free, open-source Mac menu-bar apps and terminal tools, all on one site: **[apps.roypadina.synology.me](https://apps.roypadina.synology.me/)**.

- [MaccyPlus](https://apps.roypadina.synology.me/apps/maccyplus/) — Maccy, plus automation: rules, hotkeys, plugins and a CLI for AI agents.
- [MeetAlert](https://apps.roypadina.synology.me/apps/meetalert/) — Meeting alerts you can't miss: a popup that stays, a phone push that escalates.
- [PullPing](https://apps.roypadina.synology.me/apps/pullping/) — Know when your pull requests need you, across every GitHub account.
- [SmartHiddenBar](https://apps.roypadina.synology.me/apps/smarthiddenbar/) — Hide the menu bar clutter. Reach it in one click.
- [Window Organizer](https://apps.roypadina.synology.me/apps/window-organizer/) — Clear the desk in one keystroke.

## Support

NtfyBar is free and open source. If it saves you time, a coffee keeps the next one coming:

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/roypadina)

Once in a while, NtfyBar asks too. A small receipt card shows up a few seconds after you handle a notification. It only appears after NtfyBar has delivered more than 100 notifications, and at most 3 times a year. "Ask me in 2 weeks" snoozes it, and "Nope, don't ask again" keeps it away until the next major version. It never shows after a high-priority or urgent message, over another NtfyBar popup or while you type, hold a mouse button or have a menu open, and never takes keyboard focus. An unanswered card fades after 5 minutes (or 2 minutes without input, or when your Mac sleeps or locks) and counts as "Ask me in 2 weeks".

## License

[MIT](LICENSE) © Roy Padina. ntfy tag emoji list from [ntfy](https://github.com/binwiederhier/ntfy)
(Apache-2.0), based on [gemoji](https://github.com/github/gemoji) (MIT). NtfyBar is not affiliated with ntfy.
