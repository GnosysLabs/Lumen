#!/bin/sh
# The Mac release, built on this Mac: Developer ID signed and notarized DMG,
# the signed update manifest the built-in updater needs, and a DRAFT GitHub
# release with them. Publishing stays a separate, deliberate step:
#   gh release edit vX.Y.Z --draft=false --latest
#
#   scripts/release_mac.sh [NOTES.md]     (make release-mac)
#
# Before: bump CFBundleShortVersionString in app/Resources/Lumen-Info.plist,
# commit, `git tag -a vX.Y.Z`, push main and the tag. Needs the Developer ID
# identity and notary profile (LUMEN_SIGN_ID, LUMEN_NOTARY_PROFILE, defaults
# below) and the update key in the login Keychain (scripts/sign_update.py).
# Without NOTES.md GitHub writes the notes from the commits.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
fail() { printf 'error: %s\n' "$1" >&2; exit 1; }

PY="$ROOT/.venv/bin/python"
[ -x "$PY" ] || fail "missing .venv: make venv"
NOTES="${1:-}"
[ -z "$NOTES" ] || [ -f "$NOTES" ] || fail "no notes file $NOTES"
VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw app/Resources/Lumen-Info.plist)"
TAG="v$VERSION"

[ -z "$(git status --porcelain --untracked-files=no)" ] || fail "commit your changes first"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || fail "no tag $TAG: git tag -a $TAG -m \"Lumen $VERSION\""
[ "$(git rev-parse HEAD)" = "$(git rev-parse "$TAG^{commit}")" ] || fail "HEAD is not $TAG"
git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null || fail "push the tag first: git push origin $TAG"
if gh release view "$TAG" >/dev/null 2>&1; then fail "a release $TAG already exists on GitHub"; fi

export LUMEN_SIGN_ID="${LUMEN_SIGN_ID:-Developer ID Application: Gnosys Labs LLC (4PDUNTF69S)}"
export LUMEN_NOTARY_PROFILE="${LUMEN_NOTARY_PROFILE:-AC_NOTARY}"
scripts/build_dmg.sh --check
"$PY" scripts/sign_update.py sign --version "$VERSION"

OUT="$ROOT/build/release/$TAG"
rm -rf "$OUT"
mkdir -p "$OUT"
cp dist/Lumen.dmg "$OUT/Lumen-macOS.dmg"
cp dist/lumen-update.json dist/lumen-update.json.sig "$OUT/"
(cd "$OUT" && shasum -a 256 Lumen-macOS.dmg lumen-update.json lumen-update.json.sig > SHA256SUMS && cat SHA256SUMS)

if [ -n "$NOTES" ]; then set -- --notes-file "$NOTES"; else set -- --generate-notes; fi
gh release create "$TAG" "$OUT/Lumen-macOS.dmg" "$OUT/lumen-update.json" "$OUT/lumen-update.json.sig" \
  "$OUT/SHA256SUMS" --draft --verify-tag --title "Lumen $VERSION" "$@"
echo "Draft release $TAG is up. Read it, then publish: gh release edit $TAG --draft=false --latest"
