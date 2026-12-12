# 04 — Test Plan

Tests are written **before or with** each feature (test-first for everything in `NimoCore`). A phase can't close until its tests pass in CI.

## 1. Test layers

| Layer | Tool | What | Runs |
|---|---|---|---|
| Unit | **Swift Testing** (`@Test`) in each package | All pure logic in NimoCore / NimoSyntax / NimoLargeFile | Every push (< 1 min) |
| Property / fuzz | Swift Testing with random generators; libFuzzer target for parsers | Encoding detection, line-ending conversion, text tools, large-file index, session file decoding | Every push (short) + nightly (long) |
| Integration | XCTest in app test target | NSDocument open/save/autosave, session restore, bookmarks, tree-sitter + text view together | Every push |
| UI | **XCUITest** | Real user flows (below) | Every PR + nightly |
| Snapshot | Image snapshots of editor, themes light/dark, status bar | Catch visual regressions in the design | Every PR |
| Performance | `XCTMetric` (clock, memory, CPU) with **budgets that fail the build** | See §4 | Nightly + before release |
| Sandbox / release | Archive signed build, run smoke suite **inside the sandbox** on a clean macOS VM | Entitlements actually work | Before every TestFlight / release |
| Accessibility | XCUITest accessibility audit (`performAccessibilityAudit`) + manual VoiceOver checklist | Labels, focus order, contrast | Every PR (audit), per phase (manual) |
| Sanitizers | Thread Sanitizer, Address Sanitizer, Swift 6 strict concurrency | Races, memory bugs | Nightly |

## 2. Test-file corpus (`TestFixtures/`)
A fixed folder of tricky files used across all layers:
- UTF-8 with/without BOM, UTF-16 LE/BE with BOM, UTF-32, Latin-1, Windows-1252, Shift-JIS, GB18030, invalid UTF-8 bytes
- LF, CRLF, CR, **mixed** line endings; no trailing newline; empty file; single 0-byte file
- 10 MB single-line minified JSON; 100k-line source file; file with 1 million very short lines
- Emoji, combining characters, RTL (Arabic/Hebrew), CJK, zero-width characters, NUL bytes, binary file
- Generated on demand (not in git): 500 MB and 2 GB log files
- Files with read-only permissions, files locked by another app, files with extended attributes, symlinks, files on iCloud Drive

## 3. Test cases by feature (initial set — grows with each feature)

### Files & documents (E1, E6, E7)
- T-F01 Open each corpus file → content shown, detected encoding & EOL match expected table
- T-F02 Save without edits → file bytes identical to original (byte-for-byte round trip, BOM kept)
- T-F03 Edit + save CRLF file → stays CRLF; mixed EOL file → warn, keep or normalise per setting
- T-F04 "Reopen with encoding" Latin-1 → Windows-1252 changes display without modifying disk
- T-F05 "Convert to UTF-8" then save → valid UTF-8 on disk
- T-F06 Invalid bytes → opens with replacement chars + warning, **never** silently saves corrupted data
- T-F07 Save to read-only location → clear error, Save As offered, no data loss
- T-F08 File changed on disk by another app → prompt reload (or auto-reload if unmodified)
- T-F09 Save is atomic: kill the process during save → original file intact
- T-F10 Binary file → refuse or open read-only with warning

### Forever tabs / session (E2, E3)
- T-S01 Create 20 untitled tabs with text, quit → relaunch → 20 tabs, same order, text, cursor, scroll
- T-S02 `kill -9` while typing → relaunch → lost at most the last 300 ms of typing
- T-S03 Saved-file tab, quit, relaunch → file reopened via bookmark inside sandbox
- T-S04 File deleted/moved while app closed → tab restored from snapshot + "file missing" banner
- T-S05 Corrupt `session.json` → app starts, recovers all readable tabs, backs up bad file
- T-S06 Reopen closed tab (⇧⌘T) restores last 20 closed tabs
- T-S07 Session folder never grows unbounded (closed tabs' snapshots cleaned up)

### Editing (E4, E5, E9, E10)
- T-E01 Undo/redo across 10k edits; undo after save; undo across tab switch
- T-E02 Auto-indent for each language; auto-pair doesn't double-insert closing bracket
- T-E03 Go to line beyond end → last line; line 0/negative rejected
- T-E04 Multi-cursor: ⌘D adds next match, typing edits all, undo is one step
- T-E05 Column selection over lines of different lengths, with tabs, with emoji
- T-E06 Line numbers stay aligned with wrapped lines and after font change

### Find & replace (F1–F4)
- T-R01 Literal, case-sensitive, whole word, regex find — counts match a reference implementation
- T-R02 Replace with `$1` and `\1` give same result; `\n` in replace inserts newline
- T-R03 Replace All is a single undo step
- T-R04 Catastrophic regex `(a+)+$` on long input → cancellable, UI stays responsive
- T-R05 Invalid regex → inline error, no crash
- T-R06 Find in Files: respects folder access, skips binary files, honours include/exclude globs, Replace in Files shows preview and is undoable
- T-R07 Search in Unicode text: case-insensitive with Turkish İ, German ß, combining marks

### Syntax (S1–S3)
- T-X01 Each language: sample file → snapshot of token colours
- T-X02 Detection: extension, shebang (`#!/usr/bin/env python3`), no extension JSON, `Dockerfile`, `Makefile`
- T-X03 Typing in middle of a 100k-line file re-highlights only affected region (measure)
- T-X04 Minified 10 MB line → highlighting skipped with hint, typing still fast

### Text tools (T1–T7)
- Each tool has table-driven unit tests: input → expected output, including empty input, single line, trailing newline kept, CRLF kept, Unicode. Examples:
  - T-T01 Sort natural: `file2, file10, file1` → `file1, file2, file10`
  - T-T02 Remove duplicates keeps first occurrence order
  - T-T03 JSON format of invalid JSON → error with line:col, text unchanged
  - T-T04 Base64 round trip for random bytes (property test)
  - T-T05 snake_case ↔ camelCase round trip on identifiers
  - T-T06 Every tool applied to a selection only changes the selection; one undo step

### Large files & compare (B1, C1)
- T-B01 2 GB log opens to first screen within budget, memory within budget
- T-B02 Go to line 10,000,000 → correct line (verified against `sed -n`)
- T-B03 Search streams, can be cancelled, finds matches across mmap chunk boundaries
- T-B04 File truncated/grown while open → no crash, prompt to reload
- T-C01 Diff of identical files → "no differences"; one-line change → exactly one hunk
- T-C02 Diff property test: applying computed diff to A gives B

### Licensing (StoreKit 2)
- T-L01 With StoreKit configuration file: trial start, trial expiry (time-travel), purchase, restore, refund/revoke
- T-L02 Offline launch after purchase → still unlocked
- T-L03 Trial expired → editing and **saving still possible for existing tabs**? (decide; never hold user data hostage — at minimum Save/Copy always work)

### Security / sandbox
- T-Y01 Built app's entitlements match the approved list exactly (script compares `codesign -d --entitlements`)
- T-Y02 App makes **zero network connections** during a full UI test run (check with Little Snitch/`nettop` on CI VM) — MAS build
- T-Y03 Fuzz: 1M random files into encoding detector, tree-sitter, line indexer → no crash, no hang > 1 s
- T-Y04 Privacy manifest present and valid in the archive
- T-Y05 Hardened runtime + library validation on (`codesign --display --verbose`)

### UI flows (XCUITest)
- U-01 First launch → onboarding → empty untitled tab, cursor ready
- U-02 Open file via ⌘O, edit, ⌘S, close, Open Recent
- U-03 Find/replace bar keyboard-only
- U-04 Command palette runs a text tool
- U-05 Switch theme light/dark, follow system
- U-06 Accessibility audit passes on main window, settings, palette, find bar

## 4. Performance budgets (on M1 MacBook Air, release build)

| Metric | Budget |
|---|---|
| Cold launch → window ready to type | < 500 ms |
| Idle memory, one empty tab | < 60 MB |
| Keystroke → glyph on screen (typing latency) | < 16 ms (one frame) |
| Open 10 MB source file → highlighted first screen | < 300 ms |
| Open 100 MB file → first screen | < 1 s |
| Open 2 GB log (large-file mode) → first screen | < 2 s, memory < 300 MB |
| Find All in 100 MB file | < 1.5 s |
| Restore 50-tab session | < 1 s |

Any regression > 10 % fails the nightly build.

## 5. Definition of done (every feature)
1. Unit + integration tests written and green
2. UI test for the main flow
3. Works in a **sandboxed, signed** build
4. Meets performance budgets
5. VoiceOver labels present, keyboard reachable
6. Light + dark mode checked
7. Docs/changelog updated
