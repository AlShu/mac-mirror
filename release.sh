#!/bin/bash
# Build a signed release into dist/, ready to upload anywhere (project site, GitHub
# release, a local folder). Run on a Mac after bumping VERSION:
#
#   NOTES="Window mode, laser eye" ./release.sh
#
# dist/
#   ScreenPeek-<v>.zip   what the app's updater downloads (signed, see latest.json)
#   ScreenPeek-<v>.dmg   for people installing by hand
#   ScreenPeek.dmg       same, stable name for a "download latest" link
#   latest.json          the update feed the app reads
#   version.txt          just the version number, for scripts/humans
#
# Upload ALL of dist/ to the same folder, e.g. https://…/download/ — latest.json
# refers to the zip by a relative name. Test locally first:
#   (cd dist && python3 -m http.server 8000)   → menu: Update Source… → This Mac
set -euo pipefail

cd "$(dirname "$0")"

VERSION="$(tr -d ' \n' < VERSION)"
NAME="ScreenPeek"

if [ ! -s update-public-key.txt ]; then
    echo "No update-public-key.txt. Create the signing key once with:" >&2
    echo "  swift scripts/update-key.swift generate > update-public-key.txt" >&2
    exit 1
fi
# The key the app will trust must be the one we sign with.
if [ "$(swift scripts/update-key.swift public)" != "$(tr -d ' \n' < update-public-key.txt)" ]; then
    echo "update-public-key.txt does not match your private key — refusing to release." >&2
    exit 1
fi

./build.sh

echo "==> Packaging $NAME $VERSION"
rm -rf dist
mkdir -p dist
ZIP="$NAME-$VERSION.zip"
ditto -c -k --keepParent "$NAME.app" "dist/$ZIP"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$NAME.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "$NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO "dist/$NAME-$VERSION.dmg"
cp "dist/$NAME-$VERSION.dmg" "dist/$NAME.dmg"

echo "==> Signing the update"
SIGNATURE="$(swift scripts/update-key.swift sign "dist/$ZIP")"
SHA256="$(shasum -a 256 "dist/$ZIP" | cut -d' ' -f1)"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Info.plist)"

VERSION="$VERSION" ZIP="$ZIP" SIGNATURE="$SIGNATURE" SHA256="$SHA256" MIN_MACOS="$MIN_MACOS" \
NOTES="${NOTES:-}" /usr/bin/python3 - > dist/latest.json <<'PY'
import json, os
print(json.dumps({
    "version": os.environ["VERSION"],
    "url": os.environ["ZIP"],
    "signature": os.environ["SIGNATURE"],
    "sha256": os.environ["SHA256"],
    "minimumSystemVersion": os.environ["MIN_MACOS"],
    "notes": os.environ["NOTES"],
}, indent=2))
PY
echo "$VERSION" > dist/version.txt

echo ""
ls -lh dist
echo ""
echo "Upload everything in dist/ to one folder, e.g.:"
echo "  rsync -av dist/ you@server:/var/www/mac-remote-screen/download/"
echo "  gh release create v$VERSION dist/*        # GitHub: feed = releases/latest/download/latest.json"
