# Rule for changes

NtfyBar has two apps: Swift for the Mac (here, `Sources/`) and C# for Windows, in its own repo [NtfyBar-Windows](https://github.com/roypadina/NtfyBar-Windows), which holds this repo as a pinned submodule.

**A change to what the app decides, stores or says is done when both repos have it.** This repo is the source of the shared files (`Resources/BundledPlugins`): change them here, never in the Windows repo's submodule. Order:

1. Commit here.
2. In the Windows repo: move the pin (`external/NtfyBar`), change the C# code, run the tests, push.

Every change here gets a line in the Windows repo's `MAC-CHANGES.md` (`to do`, `done` or `not for Windows`): the maintainer decides, so ask.

A fix that starts on Windows: push it, bring it here, then set `twin-seen` here to that Windows commit. A Windows change this app does not need: move `twin-seen` and say why in the commit. The `Twin` workflow keeps one issue labelled `twin` with the Windows commits nobody has looked at.
