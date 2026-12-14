#!/bin/zsh
# Publishes a release made by tools/release.sh:
#   - the GitHub release v<version>, with the .dmg attached
#       https://github.com/sumankalyan123/nimopad/releases
#   - the download page and the update feed, on the gh-pages branch
#       https://sumankalyan123.github.io/nimopad/            (installed copies read appcast.xml)
#
#   tools/publish.sh 0.1.0
#
# The commit the app was built from (dist/<version>/source-commit.txt) must already be pushed.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
VERSION=${1:?Usage: tools/publish.sh <version>}
OWNER=${NIMO_OWNER:-sumankalyan123}
REPO=${NIMO_REPO:-nimopad}
DMG="$ROOT/dist/$VERSION/Nimopad-$VERSION.dmg"
COMMIT_FILE="$ROOT/dist/$VERSION/source-commit.txt"
TAG="v$VERSION"

say() { print -P "%F{cyan}▸%f $*"; }
fail() { print -P "%F{red}✗%f $*" >&2; exit 1; }

[[ -f "$DMG" ]] || fail "No $DMG — run tools/release.sh first."
[[ -f "$COMMIT_FILE" ]] || fail "No $COMMIT_FILE — run tools/release.sh first."
COMMIT=$(<"$COMMIT_FILE")
grep -q "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" website/appcast.xml || fail "website/appcast.xml has no $VERSION entry."
grep -q "releases/download/$TAG/Nimopad-$VERSION.dmg" website/appcast.xml || fail "The feed's download link isn't the GitHub release $TAG."
command -v gh >/dev/null || fail "Needs the GitHub CLI (gh)."
if [[ -z "${GH_TOKEN:-}" ]]; then
  GH_TOKEN=$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill 2>/dev/null | sed -n 's/^password=//p')
  export GH_TOKEN
fi
gh api "repos/$OWNER/$REPO/commits/$COMMIT" >/dev/null 2>&1 || fail "Commit ${COMMIT:0:7} (the one built) isn't on GitHub yet. Push it first."

# --- 1. The GitHub release, with the .dmg ------------------------------------------------
NOTES=$(mktemp)
awk -v v="$VERSION" '$0 ~ "^## v?"v"([^0-9.]|$)" {on=1; next} /^## / {on=0} on' CHANGELOG.md > "$NOTES"
cat >> "$NOTES" <<EOF

---
Requires macOS $(sed -n 's/^ *MACOSX_DEPLOYMENT_TARGET: *"\(.*\)"/\1/p' project.yml | head -1) or later · Apple silicon and Intel.
Download **Nimopad-$VERSION.dmg** below, open it and drag Nimopad to Applications. Website: https://$OWNER.github.io/$REPO/
EOF
if gh release view "$TAG" --repo "$OWNER/$REPO" >/dev/null 2>&1; then
  say "Release $TAG exists — replacing its .dmg…"
  gh release upload "$TAG" "$DMG" --repo "$OWNER/$REPO" --clobber
else
  say "Creating release $TAG on ${COMMIT:0:7}…"
  gh release create "$TAG" "$DMG" --repo "$OWNER/$REPO" --target "$COMMIT" \
    --title "Nimopad $VERSION" --notes-file "$NOTES"
fi
rm -f "$NOTES"
git fetch -q --tags origin 2>/dev/null || true

# --- 2. The website (gh-pages branch) ------------------------------------------------------
TEMP_ROOT="${TMPDIR:-/tmp}"
WORK="${TEMP_ROOT%/}/nimopad-publish"
rm -rf "$WORK"
URL="https://github.com/$OWNER/$REPO.git"
if git ls-remote --exit-code --heads "$URL" gh-pages >/dev/null 2>&1; then
  git clone -q --depth 1 --branch gh-pages "$URL" "$WORK"
else
  mkdir -p "$WORK" && git -C "$WORK" init -q -b gh-pages && git -C "$WORK" remote add origin "$URL"
fi
cp website/index.html website/icon.png website/appcast.xml "$WORK/"
touch "$WORK/.nojekyll"   # serve the files as they are

cd "$WORK"
git add -A
if git diff --cached --quiet; then
  say "Website already up to date."
else
  git -c user.name="$(git -C "$ROOT" config user.name)" -c user.email="$(git -C "$ROOT" config user.email)" \
    commit -q -m "Website: Nimopad $VERSION"
  git push -q origin gh-pages
  say "Website pushed."
fi
cd "$ROOT"
rm -rf "$WORK"

# GitHub Pages serves the gh-pages branch. (Turned on once; harmless afterwards.)
if ! gh api "repos/$OWNER/$REPO/pages" >/dev/null 2>&1; then
  gh api -X POST "repos/$OWNER/$REPO/pages" -f "source[branch]=gh-pages" -f "source[path]=/" >/dev/null
  say "Turned on GitHub Pages."
fi

say "Release: https://github.com/$OWNER/$REPO/releases/tag/$TAG"
say "Website: https://$OWNER.github.io/$REPO/  (changes can take a minute or two to appear)"
say "Feed:    https://$OWNER.github.io/$REPO/appcast.xml"
