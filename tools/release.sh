#!/bin/zsh
# Builds a Nimopad release for the website.
#
#   tools/release.sh              # the version in project.yml (MARKETING_VERSION)
#   tools/release.sh --allow-dirty   # try it with uncommitted changes (never publish that)
#
# Makes, in dist/<version>/:
#   Nimopad-<version>.dmg    the download (Intel + Apple silicon in one app)
#   source-commit.txt        the commit it was built from (tools/publish.sh tags it)
# (Only the .dmg: an unpacked Nimopad.app here would show up in Spotlight as a second Nimopad.)
# and updates website/appcast.xml (the update feed) and website/index.html (download page).
# Publish both with tools/publish.sh.
#
# Signing:
#   - Updates are signed with ~/.nimopad/update-signing-key (Sparkle EdDSA). Keep a backup:
#     without it, people who installed Nimopad can never get another update.
#   - Set DEVELOPER_ID (e.g. "Developer ID Application: Your Name (TEAMID)") and
#     NOTARY_PROFILE (from `xcrun notarytool store-credentials`) once you have an Apple
#     Developer account; then the app is signed and notarized so other Macs open it normally.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
ALLOW_DIRTY=0
[[ "${1:-}" == "--allow-dirty" ]] && ALLOW_DIRTY=1

say() { print -P "%F{cyan}▸%f $*"; }
fail() { print -P "%F{red}✗%f $*" >&2; exit 1; }

VERSION=${NIMO_VERSION:-$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml | head -1)}
# NIMO_TEST_BUILD=1: a throwaway build for testing updates (its own app id, no checks,
# website untouched, output in $NIMO_OUT).
TEST_BUILD=${NIMO_TEST_BUILD:-0}
EXTRA_ARGS=()
if (( TEST_BUILD )); then
  ALLOW_DIRTY=1
  EXTRA_ARGS=(PRODUCT_BUNDLE_IDENTIFIER=app.nimopad.Nimopad.updatetest "NIMO_DISPLAY_NAME=Nimopad Update Test")
fi
MIN_MACOS=$(sed -n 's/^ *MACOSX_DEPLOYMENT_TARGET: *"\(.*\)"/\1/p' project.yml | head -1)
[[ -n "$VERSION" ]] || fail "No MARKETING_VERSION in project.yml"
BUILD=${NIMO_BUILD:-$(git rev-list --count HEAD)}
KEY=${NIMO_UPDATE_KEY:-$HOME/.nimopad/update-signing-key}
SITE_URL=${NIMO_SITE_URL:-https://sumankalyan123.github.io/nimopad}
DOWNLOADS_URL=${NIMO_DOWNLOADS_URL:-https://github.com/sumankalyan123/nimopad/releases/download}

[[ -f "$KEY" ]] || fail "Update signing key not found at $KEY"
if (( ! ALLOW_DIRTY )); then
  [[ -z "$(git status --porcelain)" ]] || fail "Uncommitted changes. Commit first (or use --allow-dirty to try a build)."
fi
(( TEST_BUILD )) || grep -q "^## $VERSION" CHANGELOG.md || fail "CHANGELOG.md has no '## $VERSION' section. Write the release notes first."

# Build outside ~/Documents: a sandboxed app touching ~/Documents waits on a privacy prompt.
TEMP_ROOT="${TMPDIR:-/tmp}"
WORK="${TEMP_ROOT%/}/nimopad-release"
DD="$WORK/DerivedData"
OUT="${NIMO_OUT:-$ROOT/dist/$VERSION}"
mkdir -p "$WORK" "$OUT"

say "Nimopad $VERSION (build $BUILD), macOS $MIN_MACOS or later"
command -v xcodegen >/dev/null && xcodegen generate --quiet

# Every test must pass before anything is built. (NIMO_SKIP_TESTS=1 skips them: only for
# trying the script itself, never for a release you publish.)
if (( ! TEST_BUILD )) && [[ "${NIMO_SKIP_TESTS:-0}" != 1 ]]; then
  say "Running the tests (NimoCore, then the app)…"
  swift test --package-path Packages/NimoCore > "$WORK/tests-core.log" 2>&1 \
    || { grep -E "✘|error:" "$WORK/tests-core.log" | tail -20; fail "Core tests failed (log: $WORK/tests-core.log)"; }
  rm -rf "$WORK/tests-app.xcresult"
  xcodebuild test -project Nimopad.xcodeproj -scheme Nimopad -destination 'platform=macOS' \
    -derivedDataPath "$WORK/TestDerivedData" -resultBundlePath "$WORK/tests-app.xcresult" \
    > "$WORK/tests-app.log" 2>&1 \
    || { grep -E " error:|failed \(" "$WORK/tests-app.log" | tail -20; fail "App tests failed (log: $WORK/tests-app.log)"; }
  # The app run includes the core tests again, so its total is app + core.
  APP_TOTAL=$(xcrun xcresulttool get test-results summary --path "$WORK/tests-app.xcresult" 2>/dev/null \
    | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("totalTestCount", "?"))' 2>/dev/null || echo "?")
  say "Tests passed: $(grep -o 'Test run with [0-9]* tests' "$WORK/tests-core.log" | tail -1 | grep -o '[0-9]*') core; $APP_TOTAL in the app run (app + core)"
elif (( ! TEST_BUILD )); then
  print -P "%F{yellow}!%f NIMO_SKIP_TESTS=1: tests skipped. Don't publish this build."
fi

# A fresh build folder every time: macOS clears old files out of temporary folders, and a
# half-cleared one broke a release ("There is no Info.plist found" for Sparkle).
rm -rf "$DD"

# Without a Developer ID everything is signed "ad hoc" (no team). The hardened runtime then
# refuses to load Sparkle.framework ("different Team IDs") and Nimopad quits at launch, so
# it's only turned on with a Developer ID (Apple requires it for notarization).
SIGN_ARGS=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO)
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  SIGN_ARGS=(CODE_SIGN_IDENTITY="$DEVELOPER_ID" CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=YES "OTHER_CODE_SIGN_FLAGS=--timestamp")
  say "Signing with $DEVELOPER_ID"
else
  say "No DEVELOPER_ID: signing for this Mac only (other Macs will need “Open Anyway”)"
fi

say "Building (Apple silicon + Intel)…"
xcodebuild -project Nimopad.xcodeproj -scheme Nimopad -configuration Release \
  -derivedDataPath "$DD" -destination 'generic/platform=macOS' \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CURRENT_PROJECT_VERSION="$BUILD" MARKETING_VERSION="$VERSION" \
  "${SIGN_ARGS[@]}" "${EXTRA_ARGS[@]}" build > "$WORK/build.log" 2>&1 || { tail -30 "$WORK/build.log"; fail "Build failed (full log: $WORK/build.log)"; }

APP="$DD/Build/Products/Release/Nimopad.app"
ARCHS_FOUND=$(lipo -archs "$APP/Contents/MacOS/Nimopad")
[[ "$ARCHS_FOUND" == *arm64* && "$ARCHS_FOUND" == *x86_64* ]] || fail "Expected a universal app, got: $ARCHS_FOUND"
codesign --verify --deep --strict "$APP" || fail "Code signature check failed"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" == "$VERSION" ]] || fail "Version mismatch in the built app"
say "Built: $ARCHS_FOUND"

# Smoke test: start the built app (a throwaway copy, its own app id so no real tabs are
# touched) and make sure it is still running a few seconds later.
SMOKE="$WORK/smoke/Nimopad.app"
rm -rf "$WORK/smoke"; mkdir -p "$WORK/smoke"; ditto "$APP" "$SMOKE"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.nimopad.Nimopad.smoketest" "$SMOKE/Contents/Info.plist"
codesign --force --deep --sign "${DEVELOPER_ID:--}" "$SMOKE" 2>/dev/null
"$SMOKE/Contents/MacOS/Nimopad" -NimoQuitAfter 4 >/dev/null 2>&1 &
SMOKE_PID=$!
sleep 2.5
kill -0 $SMOKE_PID 2>/dev/null || fail "The built app quit right after launch (see Console for 'Nimopad')"
wait $SMOKE_PID 2>/dev/null || true
rm -rf "$WORK/smoke"
say "Launch check passed"

rm -rf "$OUT/Nimopad.app"   # older releases left one here

say "Making the disk image…"
DMG="$OUT/Nimopad-$VERSION.dmg"
STAGE="$WORK/dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Nimopad.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Nimopad $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  codesign --sign "$DEVELOPER_ID" --timestamp "$DMG"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    say "Notarizing with Apple (takes a few minutes)…"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
fi

say "Signing the update…"
SPARKLE_BIN=$(find "$DD/SourcePackages/artifacts" -type d -path "*Sparkle/bin" | head -1)
[[ -x "$SPARKLE_BIN/sign_update" ]] || fail "Sparkle tools not found"
SIGNATURE_ATTRS=$("$SPARKLE_BIN/sign_update" --ed-key-file "$KEY" "$DMG")   # sparkle:edSignature="…" length="…"

if (( TEST_BUILD )); then
  print "$SIGNATURE_ATTRS" > "$OUT/signature.txt"
  say "Test build done: $DMG"
  exit 0
fi

git rev-parse HEAD > "$OUT/source-commit.txt"   # publish.sh tags this commit
say "Updating the feed and the download page…"
python3 "$ROOT/tools/update_site.py" \
  --version "$VERSION" --build "$BUILD" --min-macos "$MIN_MACOS" \
  --dmg "$DMG" --signature "$SIGNATURE_ATTRS" --site-url "$SITE_URL" --downloads-url "$DOWNLOADS_URL" \
  --changelog "$ROOT/CHANGELOG.md" --site "$ROOT/website"

SIZE=$(du -h "$DMG" | cut -f1 | tr -d ' ')
print
say "Done: $DMG ($SIZE)"
print "    Install on this Mac:  open \"$DMG\"  → drag Nimopad to Applications"
print "    Publish:              tools/publish.sh $VERSION"
