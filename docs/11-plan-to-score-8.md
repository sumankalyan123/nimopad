# Plan: every area above 8

**Date:** 2026-12-14 · **Starting point:** 0.1.5 (build 54)
**Based on:** `docs/09` (full review and scorecard) and `docs/10` (release readiness review). Both were checked against the code. Their new findings are real. One item is out of date: the "uncommitted website files" were committed in pull request #20.

## Where the scores stand

The two reviews score slightly differently. This table takes the lower score and sets a target for each area.

| Area | Now (lower of the two) | Target | What gets it there | Release |
|---|---:|---:|---|---|
| Scalability: many tabs | 5 | 8.5 | Phase 2 | 0.1.7 |
| Scalability: large files | 8.5 | 9 | Phase 2 (deep jumps in big files) | 0.1.7 |
| Release and distribution | 4.5 | 8.5 | Phase 1 now, Developer ID in Phase 5 | 0.1.6, 1.0 |
| Security: distribution | 4 | 8.5 | Developer ID, notarization (Phase 5) | 1.0 |
| Security: the code | 7 | 8.5 | Phase 1 (leaks, temp files, privacy manifest) | 0.1.6 |
| Tests and quality checks | 7 | 8.5 | Phase 1 (CI, release gate), Phase 4 (UI tests) | 0.1.6, 0.1.9 |
| Accessibility and languages | 5 | 8 | Phase 4 | 0.1.9 |
| User experience | 7.5 | 8.5 | Phase 3 | 0.1.8 |
| Usefulness / features | 7.5 | 8.5 | Phase 3 (folding, split view, regex find) | 0.1.8, 0.2 |
| Stability | 8 | 8.5 | Phase 1 fixes, Phase 5 beta with crash reports | 0.1.6, 1.0 |
| Architecture | 8 | 8.5 | Phase 1 logging, Phase 2 batching | 0.1.6, 0.1.7 |
| UI (look) | 8 | 8.5 | Phase 3 (smaller default toolbar) | 0.1.8 |
| Mac App Store | 2–3 | 8 | Phase 6 (separate App Store build), **only if you want it** | later |

## Phase 1 — 0.1.6: quick fixes and engineering basics

None of this needs a decision, except the licence.

1. **Compare on CR-only files.** Compare counts only LF line breaks (`CompareWindow.swift:312`). Classic Mac files skip its size limits. Count CR as well.
2. **Security-scoped folders in Find in Files.** Access to folders picked with Choose Folder… is never released (`FindInFilesPanel.swift:318`). Release it when the folder is removed.
3. **Undo Replace temp folders.** Remove leftover `nimopad-undo-*` folders at launch and quit.
4. **About window timer.** The blinking cursor keeps waking the app every 530 ms after the window closes. Stop it when the window closes.
5. **Diagnostics.** Add `os.Logger` with categories (session, files, updates, large files), so a problem a user reports can be traced in Console. Log nothing that's personal.
6. **Privacy manifest.** Add `PrivacyInfo.xcprivacy`: no tracking; reasons for `UserDefaults` and file dates.
7. **Pin Sparkle** to exactly 2.10.1 in `project.yml`, so every build uses the reviewed version.
8. **CI.** A GitHub Actions workflow on a macOS runner that runs `swift test` and `xcodebuild test` on every pull request. It's free for public repositories.
9. **Release gate.** `tools/release.sh` runs both test suites and refuses to build a release if any test fails.
10. **Legal.** Add a `LICENSE` (needs your choice) and a short privacy page on the website: "Nimopad collects nothing; it only checks for updates."
11. **Signing key backup (you).** Copy `~/.nimopad/update-signing-key` into a password manager and onto an offline drive. If it's lost, existing users can never get another update.

## Phase 2 — 0.1.7: many tabs

Measure first: a test that opens, restores, switches and edits 300 tabs, run before and after each change.

1. **Build a tab's editor only when it's first shown.** Restoring 300 tabs then creates one editor, not 300.
2. **Batch open and restore.** Rebuild the tab bar and sidebar once per batch, not twice per file. Activate only the selected tab.
3. **Lighter session saves.**
   - Moving the cursor saves the positions every few seconds and at quit, instead of rewriting everything 300 ms after each move.
   - The backup copy is written only when the tab list changes.
   - Each tab's entry is cached until that tab changes.
4. **Settings on hidden tabs.** Font size, wrap and theme apply to a hidden tab when it's next shown.
5. **Typing in big files.** `LineIndex` finds the edited line by binary search, and line starts are stored in blocks, so a keystroke costs the same whatever the file's length.
6. **Replace All over more than 50 files** runs in the background, with progress and Cancel.
7. **Reused rows** in the sidebar, Find in Files, Compare and the command palette (`makeView(withIdentifier:)`).
8. **Off the main thread:** the sidebar's folder refresh when the window comes back to the front, and Compare's file reads.
9. **Deep jumps in big files.** Syntax colouring catches up in the background instead of lexing from the top while you wait.

Targets on this Mac, checked by the benchmark test: restore 300 tabs in under 1 s; switching tabs and pressing a key stay under 16 ms with 300 tabs open.

## Phase 3 — 0.1.8: everyday editing

1. Reopen Closed Tab (⇧⌘T).
2. Regular expressions in the editor's own Find (⌘F), which needs a custom find bar. Apple's built-in find bar has no regex mode.
3. A shorter default toolbar: about 12 buttons, the rest in Customize.
4. Large-file viewer: a horizontal scroll bar, and a note saying lines are shown up to 4,000 characters.
5. Red close button: needs your decision (see below).
6. Code folding, and a split view of one file. These are the biggest items; they may become 0.2.

## Phase 4 — 0.1.9: accessibility, languages, UI tests

1. Put the interface text into a String Catalog, so it can be translated. English stays the only language until you choose others.
2. A VoiceOver pass over every screen. Fix what it finds.
3. A small UI-test target that runs Apple's automatic accessibility audit (`performAccessibilityAudit`) on the main screens, in CI.

## Phase 5 — 1.0: signed release and beta

1. **Apple Developer ID** (you: join the Apple Developer Program). Then I'll finish `release.sh`:
   - sign Sparkle's helper programs one by one with the hardened runtime;
   - check that notarization was accepted, and print Apple's log if not;
   - staple the app and the disk image;
   - check the result with `spctl`, on a second Mac too.
2. A 2–4 week public beta with 10–20 people. Crash reports are opt-in: MetricKit diagnostics that the user chooses to send.
3. Fix what the beta finds, then release 1.0.

## Phase 6 — optional: Mac App Store

A second build configuration that:
- leaves out Sparkle and its update code;
- drops the network and temporary-exception entitlements;
- keeps the privacy manifest;
- is signed for App Store distribution.

The website version stays as it is. This needs a support page and a privacy policy URL, both of which Phase 1 provides.

## Decisions needed from you

1. **Licence:** open source (MIT is the simplest), or all rights reserved? The product spec mentions a paid version. If it will be sold, keep the source public but all rights reserved, or make the repository private.
2. **Red close button:** close the window and keep Nimopad running (the usual Mac way; the Dock icon brings it back), or keep quitting?
3. **Mac App Store:** do Phase 6 or not?
4. **Developer ID:** when you plan to join the Apple Developer Program (US$99 a year).
5. **Code folding and split view:** in 0.1.8, or later in 0.2?
