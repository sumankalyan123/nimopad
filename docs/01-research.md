# 01 — Market & Competitor Research

_Researched 2026-12-12. Sources at the bottom._

## 1. The opportunity in one paragraph

Notepad++ is the most-loved "simple but powerful" editor on Windows, and it has **never had an official macOS version**. In spring 2026 an unofficial AI-assisted port shipped as "Notepad++ for Mac", got publicly disavowed by Notepad++'s creator over trademark use, and was forced to rebrand to **Nextpad++** in May 2026. Coverage was large (MacRumors, The Register, Ars, heise, Tom's Hardware), which proves two things: **(a) there is real, loud demand on Mac for this kind of app, and (b) users care about trust** — security sites warned people to scan their Macs after downloading the unofficial build. A native, trustworthy, beautifully designed Mac app that delivers the Notepad++ *workflow* (not its name or look) fills that space.

> ⚠️ Legal guardrail: we never use "Notepad++", its logo, its chameleon, or its UI in our name, marketing, or screenshots. We may say "for people who miss Notepad++-style editing on Mac" only after checking with a lawyer; safer is to describe features.

## 2. Competitor landscape (macOS)

| App | Price | Tech | Strengths | Weaknesses / gaps for us |
|---|---|---|---|---|
| **TextEdit** | Free, built in | AppKit | Always there, autosave | Rich-text by default, no tabs worth using, no syntax, no regex, no code features |
| **CotEditor** | Free, open source | Native Swift/AppKit | Fast, native, syntax, encodings, keeps unsaved docs | Plain looks; fewer power tools (no built-in compare, no macros, limited multi-file search); free → small team |
| **BBEdit** | Free mode, $59.99 licence or App Store subscription | Native | Deepest search/replace (grep, multi-file), very mature | Dated UI, steep learning curve, subscription on App Store annoys people |
| **Sublime Text** | ~$99 once | Custom C++ | Very fast, multi-cursor, huge ecosystem | Not Mac-native feel, expensive for "a notepad", not on App Store |
| **VS Code / VSCodium** | Free | Electron | Does everything | Heavy (startup, memory); overkill for quick notes/logs |
| **Zed** | Freemium | Rust + GPU | Fast, modern | A code IDE, not a notepad; account/AI-centric |
| **Nextpad++** (ex-"Notepad++ for Mac") | Free | Port of Notepad++ | Familiar to Windows users | Trust damaged, reviewers say "nothing like the Windows version", not Mac-like |
| **NoteTabs** (Jan 2026) | Paid | Native | Tabs + unsaved notes that persist | Notes app, not a power text tool |
| **Giant Log Viewer / Caxton / BigText / glogg** | Free–paid | Various | Open multi-GB logs instantly (index / memory-map) | Viewers only or separate tools; nobody combines this with a nice everyday editor |

## 3. What almost every editor has (table stakes — must have)

- Open / edit / save, New, Save As, Revert, Recent files
- Tabs, drag to reorder, close others
- Line numbers, current-line highlight, word wrap toggle, show invisibles
- Syntax highlighting for common languages
- Find & replace with **regex**, match case, whole word; find in selection
- Undo/redo, auto-indent, bracket matching
- Encodings (UTF-8/16, Latin-1, Shift-JIS…) and line endings (LF/CRLF/CR) detection + conversion
- Light/dark themes, font & size choice
- Go to line, status bar (line:col, encoding, EOL, language)
- Print, drag-and-drop files in

## 4. What Notepad++ users specifically miss on Mac

From the Notepad++ community forum and reviews:

1. **Unsaved "scratch" tabs that survive quit and restart** — the #1 habit. Open 30 untitled tabs, quit, everything is back. (Mac editors mostly force a save dialog or lose them.)
2. **Find in Files** (search/replace across a folder) with a results panel.
3. **Encoding switching** on the fly (reinterpret vs convert).
4. **Column / block selection** (Alt+drag) and **multi-editing**.
5. **Macro recording** (record keystrokes, replay N times / to end of file).
6. **Compare two files** — in Notepad++ even this needs a plugin; reviewers wish it were built in.
7. **Text tools in menus**: sort lines, remove duplicates, trim whitespace, case conversion, Base64/URL encode, JSON/XML pretty-print.
8. **Lightweight**: opens instantly, tiny memory, no account, no telemetry.

## 5. The gaps → where Nimopad wins

| # | Gap in the market | Nimopad answer | Why it matters |
|---|---|---|---|
| G1 | No native, *trustworthy* Notepad++-style editor on Mac | Native Swift app, sandboxed, on the Mac App Store, notarized, **zero telemetry, no network access at all** | App Store + "Data Not Collected" label is a trust badge the ports can't match |
| G2 | Scratch tabs lost on quit | **Forever tabs**: every tab (saved or not) autosaves to the app container and comes back exactly as left, including cursor and scroll | The single most-requested habit |
| G3 | Big logs crash normal editors | **Large-file mode**: > 50 MB opens via memory-map + line index, read-only-by-default, instant search, jump to line | Usually needs a separate tool |
| G4 | Compare needs plugins | **Built-in side-by-side diff** of two tabs, or clipboard vs tab | Daily dev / ops need |
| G5 | Text utilities scattered across apps (Boop, websites…) | **Text Tools menu + command palette**: format/minify JSON, XML, sort, dedupe, case, Base64, URL, hashes, timestamps — all offline | Privacy: people paste secrets into random websites today |
| G6 | Power editors look dated (BBEdit) or heavy (VS Code) | **Design-first**: native materials, great typography, smooth animations, curated themes | Our stated differentiator |
| G7 | Pricing fatigue (subscriptions, $99) | **One-time price, fair** (target €14.99–19.99), free trial | Positioned between free CotEditor and BBEdit/Sublime |

### Deliberately NOT building (keeps us minimal)
- No AI features, no accounts, no cloud sync service of our own (iCloud Drive files just work via Finder)
- No plugin system in v1 (security + App Store review complexity)
- No terminal, git, LSP / IDE features — this is a notepad, not an IDE
- No rich text / Markdown WYSIWYG (maybe a Markdown *preview* later)

## Sources
- [MacRumors — Notepad++ creator calls out 'fake' Mac app](https://macrumors.com/2026/05/04/notepad-plus-plus-trademark-violation/)
- [MacRumors — Mac port renamed Nextpad++](https://www.macrumors.com/2026/05/13/notepad-plus-plus-mac-nextpad-dispute-settlement/)
- [The Register — Notepad++ dev demands unofficial macOS rename](https://www.theregister.com/2026/05/04/notepad_dev_demands_unofficial_macos/)
- [Cybersecurity News — fake Notepad++ for Mac website](https://cybersecuritynews.com/beware-of-fake-notepad-for-mac-website/)
- [MacRumors forum — "Notepad++ comes to Mac after 20-year wait"](https://forums.macrumors.com/threads/notepad-code-editor-comes-to-mac-after-20-year-wait-updated.2481671/)
- [Notepad++ community — macOS thread](https://community.notepad-plus-plus.org/topic/19713/macos/2)
- [Softpedia — Notepad++ review (compare needs a plugin)](https://www.softpedia.com/reviews/windows/notepad-plus-plus-review-537239.shtml)
- [Notepad++ macros manual](https://people.wou.edu/~marussell11/Notepad++/user.manual/documentation/notepad-user-manual/macros.html)
- [Barebones — BBEdit comparison & pricing](https://barebones.com/products/bbedit/comparison.html)
- [AppMus — CotEditor vs BBEdit](https://appmus.com/vs/coteditor-vs-bbedit)
- [Zed — compare with Sublime](https://zed.dev/compare/sublime)
- [Sublime forum — Zed vs Sublime speed](https://forum.sublimetext.com/t/zed-is-faster-than-sublime-text4/67482)
- [Product Hunt — NoteTabs](https://www.producthunt.com/products/notetabs)
- [Michael Tsai — Viewing large text files](https://mjtsai.com/blog/2023/05/25/viewing-large-text-files/)
- [AlternativeTo — BigText](https://alternativeto.net/software/bigtext/about/), [Caxton](https://alternativeto.net/software/caxton/about/)
- [AlternativeTo — Notepad++ alternatives for Mac](https://alternativeto.net/software/notepad-plus-plus/?platform=mac)
