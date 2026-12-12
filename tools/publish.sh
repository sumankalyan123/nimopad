#!/bin/zsh
# Publishes a release made by tools/release.sh to the website:
#   https://sumankalyan123.github.io/nimopad-releases/
#
#   tools/publish.sh 0.1.0            # copy the download page, update feed and .dmg, push
#   tools/publish.sh 0.1.0 --create   # first time only: create the public repo and turn on GitHub Pages
#
# The website lives in a separate PUBLIC repository (sumankalyan123/nimopad-releases), so the
# source code here stays private. It holds only: index.html, icon.png, appcast.xml and
# downloads/*.dmg. Installed copies of Nimopad read appcast.xml from there to find updates.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
VERSION=${1:?Usage: tools/publish.sh <version> [--create]}
CREATE=0
[[ "${2:-}" == "--create" ]] && CREATE=1
OWNER=${NIMO_RELEASES_OWNER:-sumankalyan123}
REPO=${NIMO_RELEASES_REPO:-nimopad-releases}
DMG="$ROOT/dist/$VERSION/Nimopad-$VERSION.dmg"

say() { print -P "%F{cyan}▸%f $*"; }
fail() { print -P "%F{red}✗%f $*" >&2; exit 1; }

[[ -f "$DMG" ]] || fail "No $DMG — run tools/release.sh first."
grep -q "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" website/appcast.xml || fail "website/appcast.xml has no $VERSION entry."
command -v gh >/dev/null || fail "Needs the GitHub CLI (gh)."
if [[ -z "${GH_TOKEN:-}" ]]; then
  GH_TOKEN=$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill 2>/dev/null | sed -n 's/^password=//p')
  export GH_TOKEN
fi

if ! gh api "repos/$OWNER/$REPO" >/dev/null 2>&1; then
  (( CREATE )) || fail "The public repo $OWNER/$REPO doesn't exist yet. Run again with --create (one time)."
  say "Creating the public repo $OWNER/$REPO…"
  gh api -X POST user/repos -f name="$REPO" -F private=false \
    -f description="Downloads and updates for Nimopad, the fast notepad for Mac" \
    -F has_issues=false -F has_wiki=false -F auto_init=true >/dev/null
  sleep 2
fi

WORK="${TMPDIR:-/tmp}nimopad-publish"
rm -rf "$WORK"
say "Fetching the website…"
git clone -q "https://github.com/$OWNER/$REPO.git" "$WORK"
mkdir -p "$WORK/downloads"
cp website/index.html website/icon.png website/appcast.xml "$WORK/"
cp "$DMG" "$WORK/downloads/"
touch "$WORK/.nojekyll"   # serve files as they are

cd "$WORK"
git add -A
if git diff --cached --quiet; then
  say "Nothing new to publish."
else
  git -c user.name="$(git -C "$ROOT" config user.name)" -c user.email="$(git -C "$ROOT" config user.email)" \
    commit -q -m "Nimopad $VERSION"
  git push -q origin HEAD
  say "Pushed Nimopad $VERSION"
fi

# GitHub Pages: serve the main branch. (Harmless if it's already on.)
gh api -X POST "repos/$OWNER/$REPO/pages" -f "source[branch]=main" -f "source[path]=/" >/dev/null 2>&1 || true

SITE="https://$OWNER.github.io/$REPO/"
say "Website: $SITE  (new files can take a minute or two to appear)"
say "Feed:    ${SITE}appcast.xml"
cd "$ROOT"
git tag -f "v$VERSION" >/dev/null && say "Tagged this source as v$VERSION (push tags with: git push origin v$VERSION)"
