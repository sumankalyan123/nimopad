# 02 — Product Spec & Phased Roadmap

## Product statement

**Nimopad is a fast, beautiful, native Mac notepad with power-user text tools.**
Opens instantly, never loses a tab, handles giant files, and keeps everything on your Mac.

**Target users:** developers, sysadmins/DevOps, data people, writers of quick notes, and anyone switching from Windows who misses a Notepad++-style tool.

**Platform:** macOS only. Minimum **macOS 15 (Sequoia)**; Apple Silicon + Intel (universal binary).

**Design principles**
1. *Instant* — launch-to-typing under half a second; never a spinner while typing.
2. *Never lose text* — every keystroke is safe, even in untitled tabs, even after a crash.
3. *Mac-native* — standard menus, shortcuts, Services, Quick Look, dark mode, accessibility.
4. *Private* — no network, no telemetry, no account.
5. *Minimal surface, deep tools* — a clean window; power lives in menus and the command palette.

## Feature list by priority

`P0` = MVP must ship · `P1` = v1.0 launch · `P2` = after launch

### Core editing
| ID | Feature | Pri |
|---|---|---|
| E1 | New / Open / Save / Save As / Revert / Duplicate; Open Recent | P0 |
| E2 | Tabs (native window tabs), reorder, close others/right, reopen closed tab (⇧⌘T) | P0 |
| E3 | **Forever tabs** — untitled + modified tabs restored after quit/crash with cursor & scroll | P0 |
| E4 | Line numbers gutter, current-line highlight, word wrap toggle, show invisibles | P0 |
| E5 | Undo/redo (unlimited per tab), auto-indent, auto-pair brackets/quotes, bracket match | P0 |
| E6 | Encoding detection + "Reopen with encoding" + "Convert to encoding" | P0 |
| E7 | Line endings detect + convert (LF/CRLF/CR); tabs↔spaces; indent width | P0 |
| E8 | Status bar: line:col, selection count, encoding, EOL, language, indent | P0 |
| E9 | Go to line (⌘L) | P0 |
| E10 | Multi-cursor (⌥-click, ⌘D add next match) + column/block selection (⌥-drag) | P1 |
| E11 | Code folding | P1 |
| E12 | Macro record / play / play N times / save named macros | P2 |
| E13 | Split view (same file, two panes) | P2 |

### Find
| ID | Feature | Pri |
|---|---|---|
| F1 | Find bar with regex, case, whole word, wrap; highlight all matches; count | P0 |
| F2 | Replace / Replace All with regex capture groups ($1) | P0 |
| F3 | Find in selection | P1 |
| F4 | **Find in Files** across a chosen folder, results panel, replace across files (with preview + undo) | P1 |
| F5 | Find history & saved searches | P2 |

### Syntax & languages
| ID | Feature | Pri |
|---|---|---|
| S1 | Syntax highlighting (tree-sitter) for ~25 languages: plain, JSON, YAML, TOML, XML/HTML, CSS, JS/TS, Python, Swift, Go, Rust, C/C++, Java, Kotlin, C#, PHP, Ruby, Shell, SQL, Markdown, INI, Dockerfile, Makefile, Lua, diff, log | P0 (10 langs) → P1 (all) |
| S2 | Auto-detect language by extension + shebang + content | P0 |
| S3 | Special **log** highlighting (ERROR/WARN/INFO, timestamps, IPs) | P1 |

### Text Tools (offline, command palette + menu)
| ID | Feature | Pri |
|---|---|---|
| T1 | Sort lines (asc/desc/numeric/natural), reverse, shuffle, remove duplicates, remove empty lines | P1 |
| T2 | Trim trailing/leading whitespace, join lines, split lines | P1 |
| T3 | Case: UPPER, lower, Title, camelCase, snake_case, kebab-case | P1 |
| T4 | JSON format/minify/validate; XML format | P1 |
| T5 | Base64, URL, HTML-entity encode/decode; MD5/SHA-1/SHA-256 | P1 |
| T6 | Unix timestamp ↔ date; count words/chars/lines | P1 |
| T7 | Command palette (⇧⌘P) for every command | P1 |

### Big files & compare
| ID | Feature | Pri |
|---|---|---|
| B1 | **Large-file mode** (> 50 MB): memory-mapped, line index built in background, read-only by default, search + go to line | P1 |
| B2 | Tail / follow mode for growing log files | P2 |
| C1 | **Compare** two tabs side by side (line + word diff), next/prev change | P1 |
| C2 | Compare with clipboard; compare with saved version on disk | P2 |

### Design & Mac integration
| ID | Feature | Pri |
|---|---|---|
| D1 | Light / dark / follow system; 6 curated themes (e.g. Paper, Ink, Nord-like, Solar-like — our own designs) | P0 (2) → P1 (6) |
| D2 | Font picker, size, line height, ligatures toggle | P0 |
| D3 | Smooth tab & panel animations; respects Reduce Motion | P1 |
| D4 | Minimap (optional) | P2 |
| D5 | Quick Look extension (preview files with our syntax colors) | P2 |
| D6 | macOS Services ("Open selection in Nimopad"), Dock drop, `nimo` command-line helper (direct version only) | P2 |
| D7 | Full VoiceOver support, keyboard-only use, Dynamic type sizes | P1 |
| D8 | Localisation: English + German at launch | P1 |

## Phased plan

Each phase ends with a **gate**: all tests green, performance budgets met, a signed build you use daily.

### Phase 0 — Research, design & planning (now)
- ✅ Market research (01-research.md)
- ✅ Feature spec + phases (this doc)
- ✅ Architecture, security & distribution (03-architecture.md)
- ✅ Test strategy (04-test-plan.md)
- ☐ Visual design: app icon, window mockups, 2 themes, tab bar, find bar, status bar
- ☐ Decide name (trademark search EUIPO + DPMA + USPTO), buy domains
- ☐ Enrol in Apple Developer Program (€99/yr), reserve bundle ID `app.nimopad.Nimopad` (or similar) and app name in App Store Connect
- **Gate:** you approve spec, stack, and mockups.

### Phase 1 — Foundation / MVP (≈ 3–4 weeks)
Project skeleton, CI, sandbox on from day 1. Features: E1–E9, F1–F2, S1 (10 languages), S2, D1 (2 themes), D2.
- **Gate:** daily-drivable; forever tabs survive force-quit; passes performance budgets for files ≤ 10 MB; App Store validation of an archive succeeds (TestFlight for Mac internal build).

### Phase 2 — Power features (≈ 3–4 weeks)
E10, E11, F3, F4, T1–T7, S1 (all languages), S3, D3, D7.
- **Gate:** Find in Files across 10k files < 3 s; full VoiceOver pass.

### Phase 3 — Big files & compare (≈ 2–3 weeks)
B1, C1, D1 (6 themes), D8.
- **Gate:** 2 GB log opens to first screen < 2 s with < 300 MB memory.

### Phase 4 — Ship v1.0 (≈ 2 weeks)
Polish, icon, onboarding, App Store listing (screenshots, privacy label "Data Not Collected"), pricing + free trial, website, press kit; TestFlight beta with 20–50 users; submit to App Review.
- **Gate:** approved in Mac App Store.

### Phase 5 — After launch
Direct-download version (Developer ID + notarization + Sparkle + Paddle), E12 macros, E13 split, B2 tail, C2, D4–D6, more languages, feedback-driven work.

## Monetisation (proposal)
- **Mac App Store:** free download with **14-day full trial**, then one-time **in-app unlock** (€14.99–19.99). Apple handles EU VAT as merchant of record.
- **Direct (Phase 5):** same price via Paddle or Lemon Squeezy (also merchant of record → handles VAT).
- No subscriptions. Paid major upgrades at most every 2–3 years.
