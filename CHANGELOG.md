# Changelog

Every version of Nimopad, newest first. The notes under each heading are shown in the app
(Help ▸ What's New in Nimopad, and once after an update) and in the update window.

Write headings as `## 1.2.0 — YYYY-MM-DD`. Keep notes short and about what people notice.

## 0.3.5 — 2026-12-16

More than one window.

- **New Window** (File ▸ New Window, `⇧⌘N`) opens another Nimopad window. Each window has its own tabs, split view and sidebar.
- **Move a tab to its own window.** Right-click a tab and choose **Move to New Window**, or drag the tab out of the window and let go. **Move to Window** sends it to a window you already have, and you can also drag a tab onto another window's tabs.
- **Open in New Window:** right-click a file in the sidebar.
- **Window ▸ Merge All Windows** brings every tab back into one window.
- Nimopad remembers your windows: after a restart, each one comes back with its tabs. Closing a window closes its tabs, and asks first about unsaved changes. The last window only hides, as before.

## 0.3.4 — 2026-12-15

- **Replace is easy to find.** Click the › arrow at the left of the find bar to show the Replace field (or press `⌥⌘F`). Nimopad remembers your choice, so the next `⌘F` opens Find with Replace the same way. The Replace field now lines up under the Find field.

## 0.3.3 — 2026-12-15

- **Choose what a click in the sidebar does** (Settings ▸ Files ▸ Tabs):
  - **Shows a preview; double-click keeps it.** As before, and still the default. The preview tab's name is in italics, and the next file you click replaces it.
  - **Opens it in a new tab.** Every file you click stays open.
  - **Selects it; double-click opens it.** Single clicks only select, as in Notepad++.

## 0.3.2 — 2026-12-15

Code folding, and richer colours for web pages.

- **Code folding in every language.** Click the arrow beside a line number to collapse a block to its first line and a `⋯`; click the arrow or the `⋯` to open it again. Nimopad knows the blocks of each language:
  - braces and brackets in code, JSON and CSS;
  - tags in HTML and XML;
  - sections under each heading in Markdown, and fenced code;
  - comments that run over several lines;
  - indentation in Python, YAML and plain text.
- **Fold and unfold from the keyboard:** View ▸ Code Folding has Fold (`⌥⌘[`), Unfold (`⌥⌘]`), Fold All and Unfold All. Your text is never changed. Moving the cursor into a folded block, or Find landing there, opens it.
- **HTML pages in full colour.** CSS inside `<style>` and JavaScript inside `<script>` are coloured as CSS and JavaScript, and so is the CSS in `style="…"` attributes.
- CSS rules written on one line (`p { color: red; }`) now colour their properties too.

## 0.3.1 — 2026-12-15

- **`⌘K` opens the command palette.** `⇧⌘P` still works too.
- **Format and Minify XML** (Tools ▸ XML, or the command palette). Only the spacing between tags changes; attributes, comments, CDATA and text mixed in with tags stay exactly as written. Broken XML is refused with the line that's wrong.
- **Files moved behind Nimopad's back are followed.** If a file is moved or renamed in Terminal, by git or by another app, its tab now goes with it and keeps any unsaved changes. Before, the tab was marked deleted. A file moved to the Trash still counts as deleted.

## 0.3.0 — 2026-12-15

Two tabs side by side.

- **Split view.** Press `⌘\` (or the new toolbar button) to open the tab you had before beside the one you're in. Press it again to go back to one side. With a single tab, a new empty tab opens beside it.
- **Drag a tab onto the editor** to place it: on the right half to open it beside the current tab, or on either side of a split.
- **Clear focus.** The side you're typing in stays bright and the other is gently dimmed. Click into either side to work there; the status bar and window title follow. `⌥⌘\` moves the focus across, and **Swap Sides** trades their places. Double-click the line between them to make them equal.
- **Several tabs at once.** **⌘-click** tabs to pick them one by one, **⇧-click** to pick a run. Right-click a picked tab to close, pin, show in Finder or copy the paths of all of them. With two picked, **Show Side by Side** or **Compare These Tabs**. **⌘W** closes the picked tabs.
- Split view comes back the way you left it the next time you open Nimopad.

## 0.2.5 — 2026-12-15

- **A welcoming sidebar.** With no folder open, the sidebar shows a clear **Open Folder…** button and a drop zone that lights up when you drag a folder over it. Below it are your recent folders, one click away, and a few tips for working with folders.
- **Nothing shown twice:** while the sidebar offers folders, the start screen sticks to files (Recent Files, New Tab, Open File). Hide the sidebar and the start screen offers folders again.
- **Tidier recent lists:** each recent file or folder shows just the folder it's in. Hover to see the whole path.
- **Open with Preview** in the sidebar's right-click menu for Markdown, CSV, JSON and SVG files. A tab's right-click menu can show or hide its preview too.

## 0.2.4 — 2026-12-15

Right-click menus where you need them.

- **In the editor:** right-click a file path such as `src/app.py:42` to open it at that line, or a web link to open or copy it. With text selected, find it in the file or in all files, or select every copy of it. The text tools are in a submenu and work on the selection, or on the whole file when nothing is selected. Also here: Indent, Outdent, Go to Line, the preview for this file type, Copy File Path, Show in Finder and Reveal in Sidebar. Font, Speech and other items meant for documents are gone; Spelling stays in Markdown and plain text.
- **In the log viewer:** Copy Line, and **Show Only** or **Hide Lines Like This**. "Like this" means the same message even when its numbers, times or ids differ, so one timeout finds them all.
- **In Find in Files results:** Open, Copy Line, Copy Path, Show in Finder, and **Leave Out** a file or a whole file type from the search.

## 0.2.3 — 2026-12-15

A smarter "Filter files" box in the sidebar.

- **Several words** narrow the list together, in any order: `tests image` finds ImageViewerTests.swift. A folder's name counts too.
- **Wildcards and file types:** `*.swift`, `Release0??Tests*`, `.md`.
- **Starts and ends with:** `^Image`, `Tests.swift$`. Put words in "quotes" to match them exactly.
- **Regular expressions:** `/Release\d+/` (on the path when it has a `/`).
- **Leave files out** with `!`: `.md !docs/`, `release !test`.
- Exact matches rank above scattered letters. When nothing matches, the sidebar says why or suggests what to try. Hover over the box for the full list.

## 0.2.2 — 2026-12-14

Nimopad opens pictures.

- **Pictures open in a tab:** PNG, JPEG, GIF (animated too), HEIC, WebP, TIFF, BMP, ICO and more, from File ▸ Open, the sidebar or Finder's Open With. They're read-only: Nimopad shows pictures but doesn't edit them.
- **Zoom** with ⌘+ and ⌘−, pinch on the trackpad, or the zoom menu. A picture first fits the window (small ones stay at their real size); ⌘0 shows it at actual size. Zoomed in, pixels stay sharp.
- The bar above the picture says what it is (format, size in pixels, file size). A checkerboard shows through see-through parts. Right-click to copy the picture or show it in Finder.
- **SVG files** open as code, with the picture beside it: View ▸ SVG Preview (⇧⌘M) redraws it as you type.
- A picture changed by another app is shown again.

## 0.2.1 — 2026-12-14

A design pass: the 0.2 features look and feel finished.

- **Text no longer hides under the line numbers.** In some tabs (JSON, after changing the font size) the start of each line sat under the line numbers, and wrapped lines ran past the right edge. Both are fixed.
- **Options show when they're on.** Match Case, Whole Words, Regular Expression and Follow turn the accent colour when on; Follow reads "Following".
- **Panels fade in** (the find bar, Find in Files, previews and notices) instead of popping up. Reduce Motion turns this off.
- **Settings has four tabs:** General, Files, Features and Updates.
- **Previews:** the CSV table has cleaner rows and right-aligned number columns. The JSON tree starts at the top-level keys. Markdown code blocks get a full-width panel.
- **Replace Preview** says what will be replaced with what, and its rows line up.
- **Private tabs** show a lock in the sidebar and "Private" in the status bar. The password notice is one tidy line.
- **Version History** says how old a version is and whether it matches the tab now.
- The start screen's tips cover the new features. The command palette has a rounded selection. Long folder names end in "…".

## 0.2.0 — 2026-12-14

Version history, a log viewer, quick notes from anywhere, macros, and more.

- **Version history.** Nimopad keeps a copy of each file when you open it, each time you save, and every few minutes while you edit, on your Mac, for up to 90 days. File ▸ Version History (⌥⌘Y) shows them: compare one with the current text, restore it (⌘Z undoes that), or open it as a tab. In Compare, **Use Left Change / Use Right Change** takes back just one change.
- **Private tabs.** A tab that seems to hold a password or key offers to become private: Nimopad then never writes its text to disk and keeps no versions of it. File ▸ Private Tab does it by hand. `.env` files and private keys are never copied into the history.
- **The log viewer.** `.log` files (and very large files) open in a fast viewer with **Follow** (new lines appear as they're written, like `tail -f`), **Filter** (show or hide the lines that match, also with regular expressions), coloured errors and warnings, and **Jump to Time**.
- **Quick capture.** ⌃⌥N in any app opens a new note in Nimopad; ⌃⌥⇧N a note with what's on the clipboard. Right-click selected text ▸ Services ▸ New Nimopad Note with Selection, or Add to Nimopad Note.
- **Macros.** Edit ▸ Macros: record (⌃⇧R) and play (⌃⇧P) typing, editing keys, Find Next and menu commands; run them many times or to the end of the file; save them by name.
- **Column editing.** Edit ▸ Multiple Cursors ▸ Insert Number Sequence puts 1, 2, 3… (or any start, step and padding) at every cursor. ⌥-drag makes a column of cursors.
- **A better Replace.** Preview… lists every replacement before it's made, and you choose which. Find in Files shows the replacements as you type. Save searches by name, and pick recent ones, from the bookmark menu.
- **CSV and JSON.** CSV and TSV columns each get their own colour, and Preview (⇧⌘M) shows them as a table. JSON's Preview is a tree you can fold, with Copy Path (`.items[3].name`) and Copy Value.
- **The `nimo` command** for Terminal: `nimo file.txt`, `nimo app.swift:120`, `ls | nimo`, and `nimo --wait` for git (`git config --global core.editor "nimo --wait"`). Help ▸ Install Command Line Tool… shows how.
- **Shortcuts actions:** New Nimopad Note, Add to Nimopad Note, Get Text of Front Nimopad Tab, Open in Nimopad.

## 0.1.9 — 2026-12-14

Fast with hundreds of tabs, a find bar with regular expressions, and VoiceOver.

- **Hundreds of tabs stay fast.** Opening 300 files took 41 seconds and now takes under one. Restoring 300 tabs at launch, switching tabs, typing and changing the font size are all quick however many tabs are open. Only the tab you look at is laid out.
- **Big files:** typing near the top of a file with a million lines is as fast as anywhere else, and jumping to the end of a big file no longer pauses while colours catch up.
- **Find (⌘F) has regular expressions**, whole words and match case, shows "3 of 12", highlights every match, and replaces with `$1`-style groups. Replace All is one undo step. A very slow pattern (like `(a+)+$`) can't freeze Nimopad: big searches go on in the background and stop after 5 seconds, and Find in Files moves on from a file after 3.
- **Reopen Closed Tab (⇧⌘T)** brings back the last file you closed, where its tab was.
- **The red close button** now closes the window and keeps Nimopad running, like other Mac apps. Click the Dock icon, or choose Window ▸ Nimopad (⌘0), to bring it back with every tab. ⌘Q quits.
- **Replace All across many files** works in the background, with progress and a Stop button.
- **VoiceOver** can now reach every tab (press to switch, an action to close), the toolbar, the find bar, the status bar and the large-file viewer. Every button has a name.
- **The toolbar** shows the everyday buttons, now with Undo and Redo. A new Customize button at its right end (also View ▸ Customize Toolbar…) lists every button to show or hide.
- The large-file viewer has a sideways scroll bar.
- Coming back to Nimopad no longer pauses to re-read folders on a slow drive, and Compare doesn't re-read files that haven't changed.
- Nimopad writes problems to the Mac's own log (Console), with file names hidden, so a reported problem can be traced. It collects nothing and sends nothing.
- Smaller fixes: Compare counts line breaks in classic Mac files, Undo Replace copies are cleaned up when Nimopad quits, the About window stops its animation when closed, and Find in Files releases folders it no longer needs, and thousands of extra cursors no longer slow down drawing.
- New: Help ▸ Acknowledgements, a privacy page on the website, and interface text ready for translation.

## 0.1.5 — 2026-12-14

Hardening.

- **Compare** keeps an honest limit: files with the same lines in a different order (such as a file and its sorted copy) can no longer freeze Nimopad. Closing the Compare window stops a comparison that's still running.
- **Replace All** across many files writes each file safely. If a write fails (for example, the disk is full), the file is left exactly as it was. File permissions are kept.
- A file **deleted by another app** keeps its text in the tab, marked "(deleted)". Saving asks where to put it instead of quietly bringing the file back.
- **Large files** that change on disk are read again.
- After updating from 0.1.1 or earlier, files changed while Nimopad was closed are noticed too.
- Files with **one enormous line** (minified JSON or JavaScript) open instantly in the read-only viewer instead of freezing the editor. Open as Text is still there if you need to edit.
- **Format JSON** accepts any valid JSON, including very large numbers.
- Links in the Markdown preview open only web and email addresses.
- The editor no longer shows macOS inline word predictions or Writing Tools.
- **Large files** are read without memory-mapping them, so a log that is emptied or rotated while it's open can no longer crash Nimopad. ⌘C in a large file no longer crashes it either. A large file that is deleted closes its tab. Text tools and line-ending changes no longer touch read-only large-file tabs.
- Unsaved **encoding, byte order mark and line-ending changes** to a saved file now survive quitting and reopening Nimopad.
- **Open as Text** keeps the large-file tab if the file can't be read, and keeps the tab's place.
- **Close Other Tabs**, **Close Tabs to the Right** and **Save All** ask about one file at a time. Cancel stops there.
- **Compare** stays quick on very long single lines (minified files). **Format JSON** refuses JSON nested more than 256 levels deep, which could crash or produce hundreds of megabytes.
- Pasted text takes the document's line endings. Typing with a cursor at the start of a selection no longer inserts the character twice.
- **Find in Files**: Return in the Replace field no longer starts Replace All while a search is running. Links to files are searched and stay links when replaced. Undo Replace keeps the originals on disk, not in memory.
- Find in a large file shows matches far along a very long line.
- Open Folder, Find in Files and the Command Palette work when Settings or Compare is the front window.
- Smaller fixes: untitled tabs keep their encoding across launches, folders can be dropped on the Dock icon, a tiny file with a zero byte is no longer read as UTF-16, Base64 Decode accepts line-wrapped input, HTML Unescape handles numeric entities, large-file text near a 256 KB boundary is no longer misread as another encoding, and "Save" no longer has a "…".

## 0.1.4 — 2026-12-13

Faster, with sensible limits.

- **Compare** is much faster and never freezes Nimopad: big comparisons run in the background, and texts that are too different to compare line by line say so right away. Switching back to the Compare window no longer compares again when nothing changed.
- **Open as Text** asks first for files over 100 MB and declines files too big for your Mac's memory. They stay open read-only, with Find and Go to Line.
- Reverting a file that grew past (or shrank below) the large-file size reopens it in the right viewer.
- **Replace All** across more than 50 files changes them directly on disk instead of opening every file as a tab. Files that are already open change in their tabs. **Undo Replace** puts the files back.
- Undoing a line-ending conversion also puts the status bar back.
- Settings shows changes you make from the menu or toolbar.
- Comments in CSS files are no longer partly coloured as properties.

## 0.1.3 — 2026-12-13

Keeping your text safe.

- **Format JSON only re-indents.** Key order, numbers (like `19.90`) and repeated keys stay exactly as you wrote them. Sort JSON Keys no longer changes numbers either.
- **Files changed by other apps** (git, a formatter, another editor) reload by themselves. If you have unsaved edits in that tab, Nimopad asks whether to keep your edits or load the file.
- The same happens when a file changed while Nimopad was closed, so saving can't silently replace the newer version.
- If Nimopad can't store your unsaved text (for example, the disk is full), it tells you, keeps trying, and asks about unsaved changes when you quit.
- Tabs of files that aren't available (for example, on a drive that isn't connected) are kept and come back when the files do.
- A damaged list of open tabs is restored from a backup copy.
- Find in very large files no longer crashes Nimopad.
- UTF-8 files with a byte-order mark and a damaged character now open.
- Files dropped onto the editor or the start screen open in tabs (hold ⌥ to insert the path instead).

## 0.1.2 — 2026-12-13

Fixes.

- **Print** (⌘P) works. It used to close Nimopad.
- Moving a file to the Trash from the sidebar closes its tab. If the tab has unsaved changes it stays open, so nothing is lost, and Save asks where to put it.
- Renaming or moving files in the sidebar keeps their tabs pointing at them, also in folders opened through a link.
- Saving keeps a file's line endings consistent: pasted text and text tools no longer mix Mac and Windows line breaks. Files that already had mixed line endings are saved as they came.
- Format JSON no longer changes text inside quotes.
- ⌘W closes Settings, About and other small windows. With no tabs open it does nothing, instead of quitting Nimopad.
- Word Wrap is now ⌥⌘Z, so ⌥Z types Ω again.

## 0.1.1 — 2026-12-13

A tidier window.

- The toolbar always stays on one row. Buttons that don't fit move into a **»** menu at its end.
- Fewer toolbar buttons by default. Cut, Copy, Paste, Undo, Redo and Print can be turned back on by right-clicking the toolbar.
- The tab row hides while no tab is open, and **+** now sits right after the last tab.
- The sidebar shows only what you can use: Open Tabs appears once a tab is open, and the filter box once there's something to filter.
- The start screen shows the version, with a link to What's New.

## 0.1.0 — 2026-12-12

First build for the website.

### Editing
- Forever tabs: every tab, saved or not, comes back after you quit or restart
- Syntax colours for 32 languages, Paper (light) and Ink (dark) themes
- Multiple cursors: ⌥-click, ⌘D (next match), ⇧⌘L (all matches), ⌥⌘↑/↓
- Markdown preview (⇧⌘M), command palette (⇧⌘P) and 28 offline text tools

### Finding and comparing
- Find in Files (⇧⌘F) with Replace All and Save All (⌥⌘S)
- Compare two tabs, a file, the clipboard or the saved version (⌥⌘C)
- Files over 50 MB open instantly in a read-only viewer

### Window
- Slim toolbar that wraps onto more rows in narrow windows
- Redesigned sidebar: filter files (⌥⌘O), New File / Rename / Move to Trash, drag to move, follows the tab you're on

### Updates
- Help ▸ Check for Updates…, automatic checks in Settings ▸ Updates
