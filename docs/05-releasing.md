# Releasing Nimopad (website version)

Nimopad is sold and downloaded from its own website, not the Mac App Store. Installed copies
update themselves with **Sparkle**, the standard updater for Mac apps outside the App Store.

## Version numbers

| What | Where | Example | Rule |
|---|---|---|---|
| **Version** — what people see | `MARKETING_VERSION` in `project.yml` | `0.1.0` | major.minor.fix: fixes → 0.1.1, features → 0.2.0, big change → 1.0.0 |
| **Build** — what the updater compares | set by `tools/release.sh` | `25` | number of git commits, so it always goes up |

Every version needs a section in `CHANGELOG.md` (`## 0.2.0 — 2027-01-10`). The release
script refuses to build without one, and a test checks it too. Those notes appear in the
update window, in **Help ▸ What's New in Nimopad**, and once after someone updates.

## Making a release

1. Raise `MARKETING_VERSION` in `project.yml`, and write the `CHANGELOG.md` section.
2. Commit and merge to `main`.
3. Build: `tools/release.sh`
   - first runs every test (NimoCore, then the app) and stops if any fails. Setting
     `NIMO_SKIP_TESTS=1` skips them, for trying the script only; never publish such a build.
   - builds one app for Apple silicon **and** Intel, checks it starts, makes
     `dist/<version>/Nimopad-<version>.dmg`, signs it for updates, and adds it to
     `website/appcast.xml` (the update feed) and `website/index.html` (the download page).
4. Try it: open the .dmg, drag Nimopad to Applications, run it.
5. Commit the changed `website/` files.
6. Push, then publish: `tools/publish.sh <version>`
   - makes the GitHub release `v<version>` (on the commit that was built) with the .dmg attached:
     **https://github.com/sumankalyan123/nimopad/releases**
   - copies the page and the feed to the `gh-pages` branch, which GitHub serves as the website
     **https://sumankalyan123.github.io/nimopad/**
7. Within a day, people with automatic checks on get the update; anyone can use
   **Help ▸ Check for Updates…** right away.

## Checks on every pull request

GitHub runs `.github/workflows/tests.yml` on each pull request and on `main`: the NimoCore
tests, then the app tests, on a GitHub Mac. A red cross on the pull request means a test
failed; the log is attached to the run. Speed tests allow four times as long there
(`TEST_RUNNER_NIMO_CI`), because the machines are shared.

## Interface text and translation

Text people see goes through `String(localized:)` (SwiftUI text is translatable already)
and is collected in `Nimopad/Resources/Localizable.xcstrings`. Xcode updates that catalog
whenever you build in Xcode. After a command-line build, `tools/update-string-catalog.py
<DerivedData folder>` does the same. To add a language: open the catalog in Xcode, click
**+**, pick the language and fill in the translations.

## Dependencies

Sparkle is pinned to one exact version in `project.yml` (`exactVersion`). To move to a newer
one: read its release notes, change the version, run the tests, and try an update end to end
(`NIMO_TEST_BUILD=1 tools/release.sh`).

## How people get updates

- **Help ▸ Check for Updates…** (also in the Nimopad menu): checks now and offers the update
  with its release notes — *Install Update*, *Skip This Version* or *Remind Me Later*.
- **Automatic**: on the second launch, Nimopad asks once whether to check automatically.
  It can be changed any time in **Settings ▸ Updates**, plus an option to download and
  install in the background (the new version is installed when Nimopad quits).
- The update is installed only if its signature matches the key built into Nimopad.
  Checking sends nothing about the person or their files (no system profile).

## Keys and certificates — keep these safe

- **Update signing key**: `~/.nimopad/update-signing-key` (private) — every update is
  signed with it. Its public half is `NIMO_UPDATE_PUBLIC_KEY` in `project.yml`.
  **Back it up** (e.g. in a password manager). If it's lost, installed copies can never
  accept another update; everyone would have to download a new copy by hand.
- **Apple Developer ID** (not yet): without it, other Macs show “Apple could not verify
  Nimopad” the first time, and people must click **Open Anyway** in *System Settings ▸
  Privacy & Security*. Once you join the Apple Developer Program ($99/year):
  1. In Xcode ▸ Settings ▸ Accounts, add your Apple ID and create a
     **Developer ID Application** certificate.
  2. Save notarization login once:
     `xcrun notarytool store-credentials nimopad --apple-id you@example.com --team-id TEAMID`
  3. Release with
     `DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=nimopad tools/release.sh`
     — the app is then signed, hardened, notarized and stapled, and opens normally everywhere.

## System requirements

- **macOS 15 Sequoia or later** (`deploymentTarget` in `project.yml`), including macOS 26 Tahoe.
- **Apple silicon and Intel**: every release is a universal app (the script refuses to
  publish anything else). Intel Macs that can run macOS 15 work natively, no Rosetta.

Who is told what, and when:

| Situation | What happens |
|---|---|
| Before downloading | The website lists the requirements next to the Download button. |
| macOS too old (e.g. 14 Sonoma) | macOS itself refuses to open Nimopad: “You can't use this version of the application Nimopad with this version of macOS… requires macOS 15.0 or later.” |
| An update needs a newer macOS than someone has | Each feed entry carries `minimumSystemVersion`; Sparkle doesn't offer it to them, so they keep a working version. |
| If a future version ever drops Intel | Add `<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>` to that feed entry and say so on the website; Intel Macs then stay on the last version that runs. |
| Any time | **Help ▸ System Requirements** and the About window show the requirements and this Mac's chip and macOS. |

## The two copies on your Mac

- **Nimopad** (in Applications) — the real app, `app.nimopad.Nimopad`. Your everyday tabs live here.
- **Nimopad Dev** — the copy Xcode runs, `app.nimopad.Nimopad.debug`, with its own tabs and
  settings, and updates switched off. Both can run at the same time without touching each other.
