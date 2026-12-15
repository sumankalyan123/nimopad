# Nimopad

The fast notepad for Mac. Never lose a tab.

Native macOS app (Swift 6, AppKit + SwiftUI), downloaded from its own website with built-in updates. macOS 15 or newer, Apple silicon and Intel.

## Features (so far)
- **Workspace window** — sidebar with *Open Tabs* and folder trees (File ▸ Open Folder… ⇧⌘O), horizontal tab bar, **pin tabs** (⌥⌘P), preview tabs (single-click a file), drag to reorder, ⌃Tab / ⌘1…9
- **Forever tabs** — every tab, saved or not, comes back after quit or crash; quitting never asks to save
- **Syntax colours** for 32 languages (SQL, Python, JS/TS, JSON, YAML, Markdown, HTML, CSS, Swift, Go, Rust, C/C++, Java, Kotlin, shell, logs, diff…), auto-detected, changeable from the status bar
- **Toolbar** — one slim row of flat buttons: sidebar, new/open/open folder/save, find, go to line, word wrap, invisibles, line numbers, Markdown preview, indent/outdent, language, text size, compare, pin, JSON/sort/case tools, command palette. In a narrow window the groups that don't fit move into a » menu. Right-click it (or View ▸ Toolbar Buttons) to add or remove buttons (print, undo/redo, cut/copy/paste…); View ▸ Hide Toolbar (⌥⌘T)
- **Find in Files** (⇧⌘F) — search the open folders, the open tabs or any folder; case / whole word / regex; file filters like `*.swift, !*.min.js`; results grouped by file; **Replace All** opens the changed files as tabs so you can check, undo and **Save All** (⌥⌘S)
- **Compare** (⌥⌘C) — two tabs, a file, the clipboard or the saved version side by side; changed words marked; next/previous change; ignore whitespace
- **Multiple cursors** — ⌥-click, ⌘D (next occurrence), ⇧⌘L (all occurrences), ⌥⌘↑/↓ (cursor above/below), ⌥-drag (column); typing, delete, arrows, copy/paste work at every cursor
- **Sidebar filter** (⌥⌘O) — type part of a file name to find it in every open folder (and the open tabs)
- **Sidebar** — flat, theme-coloured panel lined up with the tabs; the tree follows the tab you're on; file-type badges, indent guides, build folders dimmed; New File / New Folder / Rename / Duplicate / Move to Trash (⌘⌫), drag to move, drop files from Finder to copy, Find in Folder…; Open Tabs can be folded or turned off (Settings ▸ Sidebar)
- **Large files and logs** — files over 50 MB (Settings) and `.log` files open instantly in a read-only viewer: lines indexed in the background, Find and Go to Line, **Follow** (like `tail -f`), **Filter** (show or hide matching lines), coloured errors and warnings, **Jump to Time**; “Open as Text” to edit anyway
- **Version history** (⌥⌘Y) — a copy on open, on save and every few minutes while editing, kept on your Mac for 90 days; compare, restore, or take back single changes in Compare
- **Private tabs** — never written to disk; offered when a tab seems to hold a password or key
- **Quick capture** — ⌃⌥N in any app for a new note (⌃⌥⇧N with the clipboard); Services menu entries
- **Macros** (⌃⇧R record, ⌃⇧P play, run to the end of the file, saved by name) and **Insert Number Sequence** for column editing
- **Replace preview** and **saved searches**; Find in Files shows replacements as you type
- **Preview** beside the editor (⇧⌘M): Markdown, CSV/TSV as a table (columns coloured in the editor), JSON as a tree with Copy Path
- **`nimo` command** — `nimo file:line`, `cmd | nimo`, `nimo --wait` for git (Help ▸ Install Command Line Tool…)
- **Shortcuts actions** — new note, add to note, front tab's text, open files
- **Command palette** (⌘K, or ⇧⌘P) and **Tools** menu: format/minify JSON, sort/dedupe lines, case conversion, Base64/URL/HTML, hashes, timestamps — all offline
- Encodings (UTF-8/16/32, Windows, Japanese, Chinese…), line endings, indentation detect & convert
- Line numbers, current-line highlight, invisibles, word wrap (⌥⌘Z), auto-indent, auto-closing brackets, Go to Line (⌘L), Print (⌘P)
- **Paper** (light) and **Ink** (dark) themes, Settings window (⌘,)

## Download and updates
Nimopad is distributed from its website (not the App Store): **https://sumankalyan123.github.io/nimopad/**
- **Requires macOS 15 Sequoia or later** — one universal app for Apple silicon and Intel Macs
- Help ▸ **Check for Updates…**, automatic updates in Settings ▸ Updates (Sparkle, signed updates)
- Making a release: `tools/release.sh`, then `tools/publish.sh <version>` — see [docs/05-releasing.md](docs/05-releasing.md)

## Docs
- [Research](docs/01-research.md) — competitors, gaps, what we build
- [Product spec & roadmap](docs/02-product-spec.md) — features and phases
- [Architecture](docs/03-architecture.md) — tech stack, security
- [Test plan](docs/04-test-plan.md)
- [Design](docs/design/README.md) — logo, colours, mockups
- [Releasing](docs/05-releasing.md) — versions, updates, signing, system requirements

## Build & run
1. Install **Xcode** from the Mac App Store and **XcodeGen**: `brew install xcodegen`
2. In this folder run `xcodegen` — this creates `Nimopad.xcodeproj` from `project.yml`
3. Open `Nimopad.xcodeproj` and press **▶ Run** (⌘R)

Run the core tests: `cd Packages/NimoCore && swift test`

Run the app tests from Terminal — keep the build **outside `~/Documents`** (macOS privacy protection makes a sandboxed test app wait on a permission prompt otherwise):
```
xcodebuild -project Nimopad.xcodeproj -scheme Nimopad -derivedDataPath /tmp/NimopadDerivedData test \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 60
```

> `Nimopad.xcodeproj` is generated and not committed. Change project settings in `project.yml`, then run `xcodegen` again.
