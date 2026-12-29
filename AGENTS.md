# Rule for changes

NtfyBar has two apps: Swift for the Mac (here, `Sources/`) and C# for Windows, in its own repo [NtfyBar-Windows](https://github.com/roypadina/NtfyBar-Windows), which holds this repo as a pinned submodule.

**A change to what the app decides, stores or says is done when both repos have it.** This repo is the source of the shared files (`Resources/BundledPlugins`): change them here, never in the Windows repo's submodule. Order:

1. Commit here.
2. In the Windows repo: move the pin (`external/NtfyBar`), change the C# code, run the tests, push.

Every change here gets a line in the Windows repo's `MAC-CHANGES.md` (`to do`, `done` or `not for Windows`): the maintainer decides, so ask.

A fix that starts on Windows: push it, bring it here, then set `twin-seen` here to that Windows commit. A Windows change this app does not need: move `twin-seen` and say why in the commit. The `Twin` workflow lists the Windows commits nobody has looked at in its run summary, and opens one issue labelled `twin` when one has waited for a day.

# Texts: English and Chinese together

The Mac app is in English and Simplified Chinese (`Resources/*.xcstrings`). **A change that adds or changes a shown text brings its Chinese in the same change**; `swift test` is red otherwise.

1. The English stays in the code and is the key. SwiftUI looks its own literals up (`Text("Copy")`); a text in a `String` is `localized("Copy")`, in the files shared with other apps (Guide, feedback, support) `String(localized: "Copy")`. Whole sentences, never glued from pieces; one of something is its own text (`n == 1 ? localized("1 rule") : localized("\(n) rules")`).
2. Never for what is stored, sent, logged, compared or given to a command or plugin: that keeps its English value. One text for both uses is two things (`displayLabel` and `localizedLabel`).
3. `Scripts/l10n.py` adds the new texts to the catalogs and lists what is left. Write the `zh-Hans` value there, with the words the catalog already uses, and look at the picture: any `--render-…` option with `-AppleLanguages "(zh-Hans)"`.
4. A text that is really no shown text goes into `Tests/NtfyBarAppTests/untranslated.txt`.

A further language is one more column in the three catalogs, and its code in `LANGUAGES` in `Scripts/l10n.py`.
