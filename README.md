# Nimopad

The fast, beautiful notepad for Mac. Never lose a tab.

Native macOS app (Swift 6, AppKit + SwiftUI), built for the Mac App Store. macOS 15 or newer.

## Docs
- [Research](docs/01-research.md) — competitors, gaps, what we build
- [Product spec & roadmap](docs/02-product-spec.md) — features and phases
- [Architecture](docs/03-architecture.md) — tech stack, security, App Store checklist
- [Test plan](docs/04-test-plan.md)
- [Design](docs/design/README.md) — logo, colours, mockups

## Build & run
1. Install **Xcode** from the Mac App Store and **XcodeGen**: `brew install xcodegen`
2. In this folder run `xcodegen` — this creates `Nimopad.xcodeproj` from `project.yml`
3. Open `Nimopad.xcodeproj` and press **▶ Run** (⌘R)

Run the core tests: `cd Packages/NimoCore && swift test`

> `Nimopad.xcodeproj` is generated and not committed. Change project settings in `project.yml`, then run `xcodegen` again.
