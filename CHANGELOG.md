# Changelog

All notable changes to NtfyBar are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.19.0] - 2026-12-31

### Added
- Choose when a pop-up tells you about a new version: when it is out, once a week or never. The menu and Settings always show it, with the changes of every version you missed.
- Drag pop-ups to move them, or snooze an unread message for 15 minutes, 1 hour or 4 hours.

## [1.18.0] - 2026-12-30

### Added
- Added a switch for anonymous usage data to the Welcome window.
- **Send files from Finder.** Right-click files and choose **Send with NtfyBar** (under Services). Publish opens with them filled in; nothing goes out before you click Send. Settings › General › Sending says where to switch it on or off.
- **Command line.** Check status, change settings and prepare messages from Terminal. Choose which topics commands can read or send to in Settings.
- **Send files from Terminal.** `--send <files>` opens Publish. With `--topic <id or label>` the files go out at once only if you allowed commands to send to that topic.
- **Sender name and device tag in Settings › General.** So far they were only in `config.json`.
- **Choose the download folder** in Settings › General, and open it with **Open Downloads** in the bell's menu.
- **Test Connection** for a server: asks it with the sign-in in the fields, without saving, and says what is wrong.
- **Pictures in popups.** Once a message's picture is downloaded, its popup shows it.
- **Copy** and **Open** for each message under **Recent** in the bell's menu.
- **Mute for a while** and **Custom per priority…** on a topic's page in Settings.
- **Show Log** in Settings › General: what NtfyBar did since it started, for a bug report.
- **NtfyBar tells you when a server refuses the sign-in** or sends it to another address, once, and when an automatic download fails.

### Changed
- **Messages you send look like it.** In the panel, in History and under Recent they have a paper plane and say "sent from here". They never count as unread.
- **Files that arrive together show one notification**, "3 files saved", instead of one each. The notification of a message with an automatic download now comes when its file is saved, with **Open** and **Open folder**.
- **Search also finds the topic's label and the file name.**
- Downloaded files carry macOS's mark for files from the internet, so macOS checks apps and scripts before they run.

### Fixed
- **A message in Publish keeps its topic.** When its topic was switched off or removed, a message brought back after a quit went to another topic. NtfyBar now asks you to pick one.
- **What you sent stays yours after a restart.** A message sent shortly before NtfyBar quit, or while it was offline, came back as a new incoming one, with its notification and commands. NtfyBar now remembers what it sent until it is back, also when it quit in the middle of a send, when the server answered with an error although it had taken the message, and when the same words go out twice at once.
- A downloaded file with a very long name keeps its type, so it still opens.
- A download no longer fails when its name in the folder belongs to a link whose file is gone.

## [1.17.0] - 2026-12-29

### Added
- **NtfyBar in Simplified Chinese (简体中文).** The menu, the panel, History, popups, notifications, Settings, the Guide, and the names and settings of the bundled plugins. It follows the language of your Mac, or the one you choose for NtfyBar in System Settings › General › Language & Region › Applications. The translation is made by a machine and not yet checked by a native speaker, so corrections are very welcome on GitHub. ([#35](https://github.com/roypadina/NtfyBar/issues/35), thanks to chaigui)
- **Discard Edit.** While a topic, a server or a rule in Settings has an unsaved edit, one click drops it and brings the saved values back. Since 1.16.3 such an edit came back after every quit until you saved it or typed the old value again.

### Changed
- **Dates and times use the language of the texts around them.** On a Mac set to a language NtfyBar doesn't have, they were in that language between English texts. They are English now, in the format of your region. Nothing changes on English Macs.

### Fixed
- **A report you have not sent keeps its choices.** "Include app and Mac details", once unticked, was ticked again when the report came back after a quit. The text and the choices are now kept at every edit, so a crash loses nothing either.

## [1.16.3] - 2026-12-29

### Fixed
- **A damaged message history no longer keeps NtfyBar from starting.** It starts a new history, keeps the damaged file in its folder and tells you its name.
- **Send again sends only the rest.** When a part of what you publish went out, just what is missing stays in the window. What you type or add while a send runs stays too.
- **Unsaved work survives a quit or an update.** A message in Publish, unsaved edits in Settings and a report you were writing are back at the next start. A password or token you had not saved yet has to be typed again.
- **A rule whose topics can't be read, or whose only topic was removed, never acts on every topic.** Turned on again, it waits until you choose its topics.
- **Commands that are still waiting follow your settings.** Turn off a command, its rule or its topic, and the ones waiting in line no longer run. Commands that a quit left waiting run after the next start, unless their message counts as missed by then.
- Commands and copies keep the order of the messages, also behind a long text that is slow to arrive. A long text cut short by a crash is fetched again after a prompt restart.
- A rule that forwards to a topic whose server isn't set up no longer silences the message it came from.
- A settings file caught half-edited no longer stops your topics: NtfyBar keeps its running settings until the file is complete.
- Plugins: a button on an old pop-up does nothing after its topic moved to another server. A plugin no longer reads messages known to come from the topic's earlier server or newer than the one it handles, and is told when its message is refused right away. Removing a local plugin folder also takes back its permissions, a failed update leaves the installed version as it was, and one bad entry no longer hides a whole marketplace.

## [1.16.2] - 2026-12-29

### Changed
- **Calmer Thread pop-ups.** One message is one plain card: topic, priority and time on the top line, Copy as a small symbol beside the ✕, then the title and the text. Cards in a group use the full width. Closing details ("host: …", "log: …") are quieter, a tag the text already says is not repeated, the usual priority goes without its "Default" label, and "Show more" now also appears when wrapped lines are cut. A closed message in a group names its topic, and a closed Capsule its topic and time.
- Plugins see the label and link of a message's buttons, and only the settings that belong to them.

### Fixed
- **A saved login is only used for the server it was saved for.** After you change a server's address, Settings asks for the sign-in again. If you once changed a server's address to a server that isn't yours, set a new password or token for the old one.
- **Settings keep newer changes.** Save no longer brings back older values that changed in the meantime, and a settings file that can't be read is kept, not replaced.
- **Quitting finishes what is under way.** Messages being sent and long texts still arriving get a few seconds.
- An older long text no longer replaces newer text on the clipboard.
- A message you cleared from History stays cleared after a reconnect.
- When a plugin can't show its pop-up, or a rule's own actions all fail, you get what the topic does by itself.
- A topic with a name such as `id` or `time` no longer gets in the way of plugins.
- A rule whose topics can't be read is switched off instead of applying to every topic.

## [1.16.1] - 2026-12-28

### Fixed
- **Long message titles can be read in full.** A pop-up shows two lines of the title before it cuts it, and an opened one shows all of it. The time and buttons stay where they are.

## [1.16.0] - 2026-12-27

### Added
- **A panel on the bell.** Click it for your recent messages: read them in place, use their buttons and links, Copy, Mark Read, Delete, filter by topic or unread, and search. It works from the keyboard too (C copies, R marks read, Delete deletes). Marking several messages read, and deleting one, can be undone for ten seconds.
- **Mute a topic** for an hour, until tomorrow morning or until you turn it back on. Its messages are still stored and its commands still run.
- Choose which topics the panel lists (Settings › General › Topics in the panel).
- Settings › General › Clicking the bell opens: Panel or Menu.
- Cancel (or Escape) for a new topic, server or rule in Settings.

### Changed
- The bell's menu now opens with a right click or Control-click.
- **A new look** in light and dark for pop-ups and every window, with the priority as a pill. Island is still a small tab, in these colours instead of black.
- Settings has its pages in a sidebar, with lists and editors side by side.
- The usage report now also says what the bell opens and whether any topic is muted or left out of the panel.

## [1.15.3] - 2026-12-25

### Fixed
- Maintenance release: small internal fixes, nothing changes in how you use the app.

## [1.15.2] - 2026-12-22

### Changed
- Usage data (when on) also says how the app was installed (Homebrew or download), Sparkle's update settings, launches and whether the last run quit normally, how often Settings, the Guide and What's New are opened, and more of your settings as on/off or default/changed (never topic names, servers, commands or messages). README › Usage data lists every field.

## [1.15.1] - 2026-12-15

### Changed

- What's New now ends with a "Fixes in this update" page that lists the bug fixes of each release, starting with the fixes from 1.15.0.

## [1.15.0] - 2026-12-14

### Added

- When several messages are stacked in one pop-up, the header has a Dismiss All button that clears every message in the stack, including the ones behind "+N more", and each row has its own ✕ that dismisses just that message, without opening it first. Dismissing the last one closes the pop-up.

### Fixed

- The Ko-fi card no longer comes up right after you clear a group of messages one ✕ at a time (clearing it with Dismiss All already skipped it).

## [1.14.1] - 2026-12-13

### Added
- Every pop-up now shows the app's icon and name at its top left, so you can tell which app it comes from.

## [1.14.0] - 2026-12-13

### Fixed
- Topics that only copy to the clipboard, download attachments or run a command now also get the "N messages while away" notice instead of missing messages silently.
- A quick second network change (for example a VPN coming up right after Wi-Fi) now reconnects the stream again, so it ends up on the newest connection.
- A message that failed to save is fetched again on the next connection, even when a later message saved fine or it arrived on the very first connection.
- The bug report's title hint no longer shows another app's example.

### Changed
- A message that arrives while NtfyBar is reconnecting (after sleep, a network change or a restart) and is at most 5 minutes old is now handled like a live one: it is copied, its rules and command run, and it shows as usual. Older ones are still summed up in one notice. Unless a topic has "Also run all this for messages missed while away" on, two kinds are always summed up, never run: a message NtfyBar already received once (for example one you cleared from History), and messages a topic received before you added it or switched it on.
- If the server turns NtfyBar away (sign-in rejected or a redirect), NtfyBar now tries again when the Mac wakes or the network changes, so a short proxy or server hiccup no longer stops messages until you restart the app. It tries at most 5 times in 10 minutes, so a wrong password is far less likely to get your Mac blocked by the server; past that limit it skips wakes and network changes until the 10 minutes pass or you change the server settings. It still never follows a redirect.
- The Ko-fi card now stays away after a popup button failed, while a server shows a sign-in or redirect error, and right after a reconnect brings in late messages.
- The daily usage report also says which of my other apps are installed on the same Mac (app names from a fixed list, nothing else), so I can see which apps are used together.

## [1.13.0] - 2026-12-12

### Added
- **Report a Bug…** and **Request a Feature…** in the menu: write it in the app and it becomes a GitHub issue, no GitHub account needed. You choose whether to include the app and Mac details (versions, notification permission, how many topics, paused or not).
- Now and then, after you've handled a notification, a small card asks whether anything is broken or missing. "Don't Ask Again" stops it for good.
- Anonymous usage data, sent once a day (app and macOS version, which features are on, counts such as notifications shown). Turn it off in Settings → General → Usage Data. Details in the README.

### Changed
- After you send a bug report, the Ko-fi card waits until the next version or 30 days.
- Tipped on Ko-fi? Add your Ko-fi name to a feature request and it goes to the front of the queue.

## [1.12.0] - 2026-12-10

### Added
- Settings › General › Popup style › Messages in a group: **Click to expand** (default) or **Always expanded**.

### Changed
- Several popups at once now arrive as one group; click a row to open it. One panel shows "N messages", one row per message, newest first, at most five rows plus "+N more" (which opens History); Thread bubbles sit below the rows. Urgent rows start open, and each row keeps its own buttons and timeout. A single popup still uses its own style. One group holds every topic and stays where the first popup appeared.
- Popups never move each other: a panel keeps its place and only grows or shrinks downward. The 1.11.0 stack that pushed popups down is gone.
- Clearing a whole group with × no longer brings up the Ko-fi card.

## [1.11.1] - 2026-12-10

### Changed
- What's New after updates is always on; the Settings switch is gone.

## [1.11.0] - 2026-12-09

### Added
- Four popup styles. **Thread** gathers messages in one panel of chat bubbles, grouped by topic, newest first, with markdown, attachments and buttons intact; × dismisses them all. **Hairline** is a flat card. **Capsule** is a one-line pill and **Island** a dark tab under the menu bar; both stay small until you point at or click them.
- Settings › General › Popup style: pick a style for each priority, with Preview and Restore Defaults. Popups without a priority, like a plugin's, follow their colour: warning counts as High, critical as Urgent.
- VoiceOver announces each new popup.

### Changed
- By default, min, low and default messages join the Thread; high and urgent ones pop up on their own as a Hairline card.
- A popup that opens when you point at it pushes the popups below it down instead of covering them. When the stack fills the screen, further popups wait, hidden, until there is room; their timeout waits too.
- Popups have a new look, with text contrast of at least 4.5:1, and honour Increase Contrast, Reduce Transparency and Reduce Motion.

### Removed
- The popup's keyboard shortcuts (Return, 1–3, ⌘C, Esc). Use its buttons; the bell's menu still has Dismiss All Popups.

## [1.10.0] - 2026-12-07

### Added
- The NtfyBar Guide: a short paged tour of the menu, topics, a topic's plan, popups, shortcuts, rules and plugins, and History. It opens once on a fresh install, after the Welcome window; open it any time from the bell's menu, About or Settings › General. Skip closes it on any page.
- What's New after updates: when an update brings new features, a short What's New window shows them, once. A launch at login opens nothing; the bell's menu marks "What's New in NtfyBar" as New until you open it. Turn it off in Settings › General › Show What's New after updates.

### Changed
- The Ko-fi card's receipt says since when it counts ("12,345 notifications since 30 Nov."), and the card waits while the Guide is open and for up to a day after the Guide or What's New opened by itself.

## [1.9.0] - 2026-12-06

### Added
- A third per-topic global shortcut, Send clipboard to this topic (Settings › Topics › Shortcuts): sends your clipboard's files, picture or text to that topic, so you no longer depend on the menu's last-used topic.

### Removed
- The menu's Send Clipboard item. Use the topic's Send clipboard to this topic shortcut, or Publish….

### Changed
- The topic editor warns about a shortcut another topic (or another shortcut of the same topic) already uses as soon as you record it, not only when you click Save.

## [1.8.1] - 2026-11-30

### Fixed
- The Ko-fi support card waits until you are settled: never while you type, hold a mouse button or have a menu open.
- Clicking a notification that shows what a rule's Run command printed no longer brings up the support card, and no longer counts on it as an action taken.
- An open support card closes as "Ask me in 2 weeks" when your Mac sleeps or locks, when a NtfyBar window such as the update window takes focus, after 2 minutes without input, or when a call starts.
- Global shortcuts: with two shortcut recorders listening, stopping one no longer turns the shortcuts back on while the other still listens. A shortcut another app holds is tried again whenever an app quits.

## [1.8.0] - 2026-11-30

### Added
- Per-topic global shortcuts (Settings › Topics › Shortcuts), working anywhere on your Mac without Accessibility permission:
  - **Copy latest message** puts the topic's newest message on the clipboard (its title when it has no text). A notification says `Copied: <title>` and never shows the text itself. With no message yet, it says so.
  - **Run command on latest message** runs your command with `/bin/zsh` on the newest message (message on stdin and in `$NTFY_MESSAGE`, `$NTFY_TITLE`, `$NTFY_TOPIC`, …; 60 s limit) and copies what it prints, e.g. a 2FA code picked out of an SMS. When it prints nothing or fails, the notification says "No code found" or the first line of its error output.
  - Record a shortcut by clicking it and pressing the keys; the x clears it. A combination another topic already uses is refused when you save; one macOS refuses is saved but stays inactive, with an error under the row. In `config.json` they are `copyLatestHotkey`, `runLatestHotkey` and `runLatestCommand`, applied within 2 seconds of a hand edit.
- The rule action **Run command** can use what the command prints: **Copy what it prints** (`copyOutput`), a notification when it printed something (`outputTitle` / `outputBody`, with the new `{output}` placeholder) and another when it failed or printed nothing (`emptyTitle` / `emptyBody`; both empty = silent). For example, copy a login code out of every incoming SMS and say "Code 123456 copied" in one notification. Rules without these settings run as before.

### Fixed
- Rules editor: **Notify on failure** of a Run command action showed off while the rule actually notified (an unset value means on). It now shows on.

## [1.7.2] - 2026-11-15

### Fixed
- No longer takes focus back from another app you clicked into right after opening a window.

## [1.7.1] - 2026-11-15

### Fixed
- On macOS 14 and later, Settings, About, Welcome, History and Publish windows opened from the menu bar come to the front and stay there, instead of opening behind the app you were using.
- Check for Updates… brings the update window to the front.

## [1.7.0] - 2026-11-14

### Added
- Ko-fi support card: about 5 seconds after you handle a NtfyBar notification (a popup button, a dismissed popup or a clicked banner), a small receipt card may ask for a tip. It waits until 7 days after you install or update, and until NtfyBar has delivered more than 100 notifications as a banner or popup (counting starts with this update). It asks at most 3 times a year, and never after a high-priority or urgent message, while messages are still arriving, while your microphone is in use, while another NtfyBar popup or window is open, or while you are away. "Ask me in 2 weeks" snoozes it. "Nope, don't ask again" keeps it quiet until the next major version, and for at least 90 days. A tip keeps it quiet for 180 days. A card still open when a new popup or a NtfyBar window opens closes and counts as a snooze. An unanswered card fades after 5 minutes and counts as a snooze. The card never takes keyboard focus, and the same three choices are in the menu for keyboard and VoiceOver users. Hold ⌥ in the menu for "Show Support Prompt Now" to preview it (macOS 15 or later).

## [1.6.1] - 2026-11-04

### Added
- **Check for Updates…** (or **Install Update X.Y.Z…** once one is found) in the menu-bar menu.

## [1.6.0] - 2026-11-04

### Added
- Updates from inside the app. NtfyBar asks once, on its second launch, whether to check for updates automatically; with your yes it checks once a day (downloading the release feed from GitHub, which sends nothing about you) and asks before installing a new version. Tick "Automatically download and install updates" in that prompt to skip the question next time. Check by hand with **Check for Updates…** in the About window or Settings › About. Updates are signed, and installing one this way needs no `xattr` step.

## [1.5.0] - 2026-10-30

### Added
- A welcome window on first launch (and after this update): what NtfyBar does, where the icon is, how to add a topic, **Open at Login**, and a first step that opens **Settings › Topics**. Open it again from **Settings › About › Welcome Guide…**.
- Opening NtfyBar again while it runs (from Applications or Raycast) opens Settings, so a status icon hidden by the notch or a full menu bar is no dead end.
- The status icon turns into a crossed-out bell while notifications are paused, and goes back when a timed pause ends.
- Status menu: **Dismiss All Popups**, and **Copy Latest Message** / **Open Latest Link** at the top of **Recent**, so popup actions work without the mouse.
- Settings opens on the tab you used last.
- Removing a rule or a server with the sidebar − button, and uninstalling a plugin, now ask first (the editors already did).
- A line under **Hours** says when a quiet-hours time is not valid and is not saved yet.

### Changed
- **Open at Login** (Settings › General and the welcome window) shows the real login-item state, offers **Allow in Login Items…** when macOS needs approval, and reports a copy that is not in Applications. NtfyBar no longer registers itself as a login item on first launch; installs that already have it keep it.
- History, Publish, About and Welcome open as proper windows: NtfyBar shows in the Dock and Cmd-Tab while one is open, and hides again when the last one closes. History is released when closed.
- A failed test send says why (`Couldn't send: …`), and a plugin marketplace that can't be loaded is named with its reason.
- The Rules and Plugins tab icons are outline like the others.

### Fixed
- Opening NtfyBar again no longer shows an empty Settings window next to the real one.
- Unnamed buttons for VoiceOver: sidebar + and −, Move Up / Down, Delete Step, the rule checkbox and the step picker; the popup's hidden Cmd-C / Esc helpers and the About icons are no longer announced.

## [1.4.0] - 2026-10-25

### Added
- One plan per topic: **Settings › Topics** shows what you see (nothing, notification, popup, both), when a popup closes (Stays, 5 s … 5 min) and which sound plays — one plan for every priority and, behind one switch (**Handle important messages differently**), a second one for important messages (priority 4 and up, or urgent only); the five-row table appears only for a plan that fits neither, with a one-click way back (**Use simple settings…**).
- A plugin card (Alert Card, ACK Button, …) can be a topic's popup style, with its parameters in the topic editor.
- The topic editor lists the rules that also apply to the topic, marked **Also** or **Instead**; the sidebar sums up each topic's plan.
- Rules say **Also do the actions below** or **Instead of the topic's plan**, and the rule list shows each rule's topics.
- Save (and Remove, Send Test Message) stay pinned below the Topics and Rules editors.
- Plugins say what each one adds (popup card, rule action, rule condition).

### Changed
- New topics start with one plan for every priority (no automatic "urgent stays" or Basso/Glass sounds). Switching on **Handle important messages differently** pre-fills priority 4–5 with Stays (and Basso, if no sound is set).
- `config.json` topic shape: `alerts` (per priority) and `popup` as a style (`level`, `position`, `showCopy`, `showOpen`, optional `card`). Topics with the 1.3 keys are still read and are rewritten in the new shape on the next save.
- The first launch of 1.4 folds rules that only set a priority band's popup, sound or notification into the topic plans, once. The previous files are kept as `config.pre-1.4.json` and `rules.pre-1.4.json` and one notification says how many rules moved. Every other rule is kept as it was. To go back to 1.3.1, restore those two files.
- A rule's **Show popup** without its own timeout uses the topic plan's **Close the popup after** for that priority; a rule popup with its own timeout no longer stays for urgent messages (1.3 applied the topic's "urgent stays" to it).
- The "N messages while you were away" summary now comes for every topic whose plan shows anything (notification, popup or card), not only for topics with notifications on; a topic set to **Nothing** for every priority stays quiet.
- Quiet hours are named **Quiet hours for sending** and say that incoming messages are not affected.
- The rule action `builtin.ignore` is shown as **Skip the topic's plan** (same id).
- Settings and the popup follow the house style of the other Mac apps: sidebars with status dots and a caption (sign-in kind for servers), Save and Remove pinned below every editor, rule conditions and actions as cards (Match ALL / ANY, ⓘ for each step's description, topics as a checkbox grid), plugin source and "Unverified" pills, a centred About tab with the version, **Pause notifications** as one menu, quiet-hours times that save as soon as both are valid. The popup is 520 pt wide with larger title and buttons, tags as pills and a **More** menu; History has alternating rows.

### Fixed
- Removing a topic switches off a rule that was limited to that topic only, instead of turning it into an "Any topic" rule.

### Removed
- `notify`, `soundOverride` and `popup.enabled` / `timeoutSec` / `stickyForUrgent` / `soundByPriority` are no longer written to new config files (they are still read).

## [1.3.1] - 2026-10-25

### Changed
- Releases are now signed with a stable identity, so permissions survive future updates. After this one update you may need to re-allow notifications once.

## [1.3.0] - 2026-10-25

### Added
- Publish to a topic. Menu **Send Clipboard to “…”** sends the copied files, picture or text to the topic you last sent to; **Publish…** opens a window with topic, title, tags, priority, a message and files (Add… or drop from Finder). Text up to 2,000 bytes gets a **Copy** button on the phone, text over 4,000 bytes goes as `clip.txt`, files over 100 MB are refused. Every message carries the sender tag `ntfybar-mac` first; tag and title live under `publish` in `config.json`. Your own messages coming back are ignored, and sends from the menu or the window never hit the rules/plugins rate limit.
- A send that fails midway says how many messages went out ("sent 2 of 5, then …"); ntfy's own rate limit (HTTP 429) reads "too many messages".
- Long text that arrives as `clip.txt` or `attachment.txt` (plain text, up to 1 MB) on a topic that copies or downloads is copied and shown as text instead of a file.

## [1.2.0] - 2026-10-25

### Added
- Attachments: every popup with one gets **Copy file**, **Download** and **Open folder** buttons (saved to `~/Downloads/NtfyBar`). Two new per-topic options, **Download attachments** and **Copy the downloaded attachment**, do it on arrival; with the text copy on too, the text is copied first and the file a second later. The server's sign-in is sent only to that server, never to external attachment links; automatic downloads skip files over 100 MB.

## [1.1.1] - 2026-10-24

### Added
- Edits to `config.json` and `rules.json` made outside the app (an editor, a script, an agent) apply within 2 seconds, no restart. A file that isn't valid JSON is ignored and the running settings stay.
- **Remove Topic…**, **Remove Server…** and **Remove Rule…** buttons in their editors (the − under each list still works).

### Changed
- The Settings window is bigger and can be resized.

## [1.1.0] - 2026-10-23

### Added
- Bundled plugin **Alert Card**: a big alert card with Acknowledge and Snooze (re-sent by the ntfy server after N minutes), optional auto-dismiss, position and level choice, and a times-today badge.
- Bundled plugin **Repeat & Burst**: "not seen recently" and "burst" conditions over a topic's recent history.
- Bundled plugin **Extract**: copy a regex match, or open it in a link template.
- JSON Fields 1.1.0: "JSON field changed" condition.
- Plugin API: popups can choose `position` and `level`; plugins can declare `choice` parameters; `ntfy.publish` takes `delay` (scheduled messages, 10 s – 3 days).

### Changed
- Scheduled publishes count quiet hours at the time they will arrive, and skip the loop guard (they are meant to come back and run rules).

## [1.0.1] - 2026-10-23

### Added
- About: request a feature / contribute. Two buttons open the feature request form and CONTRIBUTING.md; Ko-fi supporters' requests go to the front of the queue.

## [1.0.0] - 2026-10-23

### Added
- Menu-bar ntfy client: topics on ntfy.sh and self-hosted servers (username/password or token), live streaming with reconnect, catch-up after sleep or offline with one summary notification.
- Per-topic actions: macOS notification, NtfyBar popup, copy to clipboard, shell command (message data via environment variables and stdin only).
- Popups: non-activating floating panels with priority colour + icon + word, markdown, ntfy action buttons, keyboard shortcuts, timeout that pauses on hover, urgent popups that stay.
- Rules with built-in conditions and actions, editable in Settings or `rules.json`.
- Plugins: sandboxed JavaScript with enforced permissions, consent, a marketplace with per-file SHA-256 verification, and two bundled examples (ACK Button, JSON Fields).
- History window with search, per-topic filter, read/unread and clearing.
- Flood guard, pause (15 min / 1 h / until resumed), quiet hours for everything NtfyBar publishes.
- Settings: General, Topics (with Send Test Message), Servers, Rules, Plugins, About.
- Universal app (Apple Silicon + Intel), macOS 14+, launch at login.
