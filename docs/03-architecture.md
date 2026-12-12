# 03 — Tech Stack, Architecture, Security & Distribution

## 1. Decision: native Swift, not Tauri

Earlier idea was Tauri + CodeMirror (cross-platform). Now that Nimopad is **macOS-only and must pass Mac App Store review**, native wins clearly:

| Concern | Native Swift (AppKit + SwiftUI) | Tauri 2 + CodeMirror | Electron |
|---|---|---|---|
| Mac App Store sandbox | First-class: NSDocument handles sandboxed file access, Open Recent, autosave, Versions for us | Possible, but sandbox plumbing (security-scoped bookmarks) must be hand-built in Rust; private-API features block MAS | Possible, heavy, many entitlements |
| Large files (100 MB–GB) | Full control: TextKit + memory-mapped custom viewer | Limited by WKWebView DOM; CodeMirror stops highlighting on large docs | Same issue, plus Chromium memory |
| Launch / memory | Fastest, smallest | Good (~40 MB idle) | Slow, ~170 MB idle |
| Native feel (menus, tabs, Services, Quick Look, VoiceOver, Dark Mode) | Free | Approximate | Approximate |
| Cross-platform later | ❌ (would need a rewrite) | ✅ | ✅ |
| Your learning curve | Swift (new, but well documented; Claude writes most of it) | Rust + TS | TS |

**Recommendation: Swift 6, AppKit for the editor and windows, SwiftUI for settings, panels and the command palette.** Cross-platform is the only thing we give up, and the spec says Mac-only.

## 2. Stack

| Layer | Choice | Why |
|---|---|---|
| Language | **Swift 6** (strict concurrency) | Apple's language; data-race safety at compile time |
| App framework | **AppKit** document app (`NSDocument`, `NSDocumentController`, native window tabs) | Sandbox, autosave, Versions, recent files, iCloud Drive files all built in |
| Secondary UI | **SwiftUI** hosted in AppKit | Fast to build beautiful settings/palette/panels |
| Text view | **Our own `NSTextView` subclass (TextKit 1 mode)** | Most stable/fast for big docs and gutters today (TextKit 2 has known scrolling/gutter issues); CotEditor proves this route |
| Syntax highlighting | **SwiftTreeSitter** (MIT) + tree-sitter grammars; highlight only the visible range, incrementally, off the main thread | Accurate, fast, incremental re-parse on each edit |
| Regex | `NSRegularExpression` (ICU); accept both `$1` and `\1` in replacements | Runtime patterns, mature, close to Notepad++ syntax |
| Diff | Swift's built-in `CollectionDifference` (Myers) for v1; histogram diff later if needed | No dependency |
| Large files | `mmap` (`Data(..., options: .alwaysMapped)`) + background line-offset index + custom Core Text viewer view | Opens multi-GB without loading into RAM |
| Persistence | `UserDefaults` for prefs; JSON session file + tab snapshots in the app's sandbox container | Simple, inspectable, testable |
| Purchases | **StoreKit 2** (MAS); licence-key adapter (Paddle) only in the later direct build | One `LicenseService` protocol, two implementations |
| Updates (direct build only) | Sparkle 2 (MIT) | Standard for notarized apps |
| Build | Xcode (latest stable), Swift Package Manager local packages, `xcodebuild` | No CocoaPods/Carthage |
| CI | GitHub Actions macOS runner: build, lint, test, archive on tags | Free for public repos, cheap for private |
| Quality | SwiftLint, swift-format, Thread Sanitizer + Address Sanitizer test runs | Catch bugs early |

**Considered and rejected for the editor core:**
- *STTextView* — great, but **GPL-3 or paid commercial licence**; we sell a closed app, so we would have to buy a licence. Keep as plan B.
- *CodeEditSourceEditor* — MIT and tree-sitter based, but its README says **not production-ready** and it needs macOS 15+. Use as a reference for our own code.

**Dependency rule:** every third-party package must be MIT/BSD/Apache, actively maintained, and audited before adding. No analytics, ads, or crash-reporting SDKs. (Apple's own opt-in crash reports in App Store Connect are enough.)

## 3. Module layout

```
Nimopad.xcodeproj
├── Nimopad/                    App target: AppDelegate, NSDocument subclass, window controllers, menus
├── NimopadTests/ NimopadUITests/
└── Packages/
    ├── NimoCore/        Pure Swift, no AppKit. Encodings, line endings, text tools, search engine,
    │                    diff, session model, settings model. ~100% unit-tested.
    ├── NimoSyntax/      tree-sitter wrapper, language registry & detection, highlight queries, theme tokens
    ├── NimoEditor/      AppKit: EditorTextView, gutter/line numbers, multi-cursor, find bar, status bar
    ├── NimoLargeFile/   mmap reader, line index, LargeFileView (read-only viewer + search)
    ├── NimoUI/          SwiftUI: settings, command palette, Find in Files panel, compare view, onboarding
    └── NimoLicensing/   LicenseService protocol, StoreKitLicenseService, (later) PaddleLicenseService
```

Rule: logic goes in `NimoCore` whenever possible, so most behaviour is tested without launching the UI.

## 4. Key designs

### Forever tabs (never lose text)
- Every document change is debounced (~300 ms) and written to `~/Library/Containers/<bundle-id>/Data/Library/Application Support/Nimopad/Session/` as `<tab-uuid>.txt` + `session.json` (tab order, cursor, scroll, encoding, language, file bookmark).
- Writes are **atomic** (write temp file → rename), so a crash mid-write never corrupts.
- Saved files: we also store a **security-scoped bookmark** so the file can be reopened after relaunch inside the sandbox. If the bookmark is stale (file moved/deleted), the tab reopens from the snapshot and shows a "file missing — Save As…" banner.
- On quit, macOS never asks "Save changes?" for untitled tabs — they just come back (configurable).

### Large-file mode
- Files > 50 MB (setting) open in `LargeFileView` instead of the normal text view.
- File is memory-mapped; a background task scans for `\n` and builds a compact offset index (UInt64 every N lines) so "go to line" and scrolling are instant.
- Only visible lines are decoded and drawn. Search streams over the mapped bytes on a background task with a progress bar and cancel.
- Read-only by default; "Edit anyway" loads fully if RAM allows (with a warning).

### Syntax highlighting performance
- Parse incrementally with tree-sitter on a background actor; the main thread only applies colour attributes for the **visible range + a margin**.
- Skip highlighting for lines > 10k characters (minified files) and show a hint.

## 5. Security & Apple requirements checklist

### Mac App Store (primary channel)
- [ ] **App Sandbox ON** (required by App Review guideline 2.4.5). Entitlements, kept to the minimum:
  - `com.apple.security.app-sandbox` = true
  - `com.apple.security.files.user-selected.read-write` = true (Open/Save panels, drag & drop, Find in Files folder)
  - `com.apple.security.files.bookmarks.app-scope` = true (reopen tabs and recent folders after relaunch)
  - **No network entitlement** — the app physically cannot send data anywhere. (StoreKit works without it.)
  - No temporary-exception entitlements (each one needs justification to App Review).
- [ ] **Hardened Runtime** on; no JIT, no unsigned executable memory, no disabled library validation.
- [ ] **No Accessibility API / CGEvent use** (common 2.4.5 rejection cause). Macros record *our own* commands, not system key events.
- [ ] No private APIs; no downloading or running code (no plugins in v1).
- [ ] **Privacy manifest** `PrivacyInfo.xcprivacy` in the bundle: `NSPrivacyTracking = false`, no tracking domains, declared required-reason APIs (UserDefaults `CA92.1`, file timestamps `C617.1`/`3B52.1` — verify codes against Apple's current list at build time). Sources disagree on whether macOS strictly requires it; we include it anyway.
- [ ] App Store privacy "nutrition label": **Data Not Collected**.
- [ ] Signed with an **Apple Distribution** certificate, uploaded as a signed `.pkg` via Xcode Organizer / `xcrun altool`/Transporter; TestFlight for Mac for beta.
- [ ] Universal binary (arm64 + x86_64), minimum macOS 15.
- [ ] Trial done the App Store way: free app + a free "14-day trial" non-consumable IAP, then a paid non-consumable unlock (guideline 3.1.1 pattern); include **Restore Purchases**.
- [ ] App name, icon, screenshots must not reference Notepad++ (trademark + guideline 5.2).

### Direct download (Phase 5)
- [ ] Separate build configuration `Direct`: same sandbox entitlements (keeps behaviour identical — sandbox is "recommended" outside MAS and is a trust signal), plus network entitlement only for Sparkle updates and licence activation.
- [ ] **Developer ID Application** certificate + Hardened Runtime + secure timestamp → **notarize** with `notarytool` → **staple** → ship `.dmg`.
- [ ] Sparkle 2 with EdDSA-signed appcast; re-sign nested Sparkle helpers inside-out (known notarization pitfall).
- [ ] Separate sandbox test pass — Developer ID builds can behave differently from App Store builds.

### Secure coding rules
- Treat every opened file as untrusted input: fuzz the encoding detector, tree-sitter parse, and large-file indexer.
- Never execute file content; no shell-outs.
- Cap regex execution time (run on a background task with cancellation) to avoid catastrophic-backtracking freezes.
- Write files atomically and preserve extended attributes/permissions; respect file locks (`NSFileCoordinator`).
- Don't log file contents.

## Sources
- [Apple — App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- [Apple — App Sandbox](https://developer.apple.com/tutorials/data/documentation/security/app-sandbox.md)
- [Apple — Accessing files from the macOS App Sandbox](https://developer.apple.com/tutorials/data/documentation/security/accessing-files-from-the-macos-app-sandbox.md)
- [Apple — Distributing software on macOS](https://developer.apple.com/macos/distribution)
- [Apple — Notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution.md)
- [Apple — Privacy manifest files](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files.md)
- [Apple forums — 2.4.5 rejection for CGEvent.post](https://developer.apple.com/forums/thread/820594)
- [Apple forums — Developer ID vs App Store sandbox difference](https://developer.apple.com/forums/thread/808940)
- [Apple forums — TextKit 2 performance issues](https://developer.apple.com/forums/thread/729491)
- [Tauri v2 — App Store distribution](https://v2.tauri.app/distribute/app-store/)
- [Tauri vs Electron 2026 numbers](https://tech-insider.org/tauri-vs-electron-2026/)
- [CodeMirror forum — highlighting stops on large docs](https://discuss.codemirror.net/t/syntax-highlighting-not-working-on-large-documents/7579)
- [CotEditor 4.3.0 release notes (async highlighting, large docs)](https://coteditor.com/releasenotes/4.3.0.en)
- [STTextView (GPL/commercial licence)](https://www.github.com/krzyzanowskim/STTextView)
- [CodeEditSourceEditor](https://github.com/CodeEditApp/CodeEditSourceEditor)
- [Sparkle notarization pitfalls](https://levelup.gitconnected.com/mac-app-notarization-rejected-with-sparkle-3-fixes-nested-helpers-get-task-allow-stapling-4b971d5b91fc)

## 6. Developer tools (what you install and why)

| Tool | What it is | Why we need it |
|---|---|---|
| **Xcode** (free, Mac App Store) | Apple's code editor + compiler + simulator of everything | The only official way to build, sign and upload Mac apps |
| **SwiftUI Previews** (inside Xcode) | Code on the left, live preview canvas on the right that redraws as you type | Design screens instantly; `#Preview { … }` also works for our AppKit editor view |
| **Instruments** (inside Xcode) | Measures speed, memory, leaks | Checking our performance budgets |
| **Apple Developer account** (€99/yr) | Your identity with Apple | Needed for signing, TestFlight and the App Store |
| **App Store Connect** (website) | Where the app listing, price and builds live | Submitting for review |
| **Claude Code** (this) | Writes and edits the Swift files | You review; Xcode builds and previews |
| InjectionIII (optional) | Hot-reloads code into the running app | Faster tweaking of animations later |
