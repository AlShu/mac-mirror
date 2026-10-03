#!/bin/bash
# Build a signed Mac release into ../dist/, ready to upload anywhere (project site,
# GitHub release, a local folder). Run on a Mac after bumping ../VERSION:
#
#   NOTES="Window mode, laser eye" ./release.sh
#
# ../dist/  (shared with the other platforms' release scripts; only Mac files are replaced)
#   MyScreen-<v>-mac.zip   what the app's updater downloads (signed, see latest-mac.json)
#   MyScreen-<v>-mac.dmg   for people installing by hand
#   MyScreen-mac.dmg       same, stable name for a "download latest" link
#   latest-mac.json          the update feed the Mac app reads (format: ../docs/protocol.md)
#   version.txt              just the version number, for scripts/humans
#
# Upload ALL of dist/ to the same folder, e.g. https://…/download/ — the feed refers
# to the zip by a relative name. Test locally first:
#   (cd ../dist && python3 -m http.server 8000)   → menu: Update Source… → This Mac
set -euo pipefail

cd "$(dirname "$0")"

ROOT=".."
DIST="$ROOT/dist"
KEYTOOL="$ROOT/release/update-key.swift"
PUBKEY="$ROOT/update-public-key.txt"
VERSION="$(tr -d ' \n' < "$ROOT/VERSION")"
NAME="My Screen"     # app bundle / DMG volume name
FILE="MyScreen"       # download file names (no spaces in URLs)

if [ ! -s "$PUBKEY" ]; then
    echo "No update-public-key.txt. Create the signing key once, from the repo root:" >&2
    echo "  swift release/update-key.swift generate > update-public-key.txt" >&2
    exit 1
fi
# The key the app will trust must be the one we sign with.
if [ "$(swift "$KEYTOOL" public)" != "$(tr -d ' \n' < "$PUBKEY")" ]; then
    echo "update-public-key.txt does not match your private key — refusing to release." >&2
    exit 1
fi

./build.sh

echo "==> Packaging $NAME $VERSION (mac)"
mkdir -p "$DIST"
rm -f "$DIST"/"$FILE"-*-mac.zip "$DIST"/"$FILE"-*-mac.dmg "$DIST/$FILE-mac.dmg" "$DIST/latest-mac.json"
ZIP="$FILE-$VERSION-mac.zip"
ditto -c -k --keepParent "$NAME.app" "$DIST/$ZIP"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$NAME.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "$NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DIST/$FILE-$VERSION-mac.dmg"
cp "$DIST/$FILE-$VERSION-mac.dmg" "$DIST/$FILE-mac.dmg"

echo "==> Signing the update"
SIGNATURE="$(swift "$KEYTOOL" sign "$DIST/$ZIP")"
SHA256="$(shasum -a 256 "$DIST/$ZIP" | cut -d' ' -f1)"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Info.plist)"

VERSION="$VERSION" ZIP="$ZIP" SIGNATURE="$SIGNATURE" SHA256="$SHA256" MIN_MACOS="$MIN_MACOS" \
NOTES="${NOTES:-}" /usr/bin/python3 - > "$DIST/latest-mac.json" <<'PY'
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
echo "$VERSION" > "$DIST/version.txt"

echo ""
ls -lh "$DIST"
echo ""
echo "Upload everything in dist/ to one folder, e.g.:"
echo "  rsync -av ../dist/ you@server:/var/www/mac-remote-screen/download/"
echo "  gh release create v$VERSION ../dist/*    # GitHub: feed = releases/latest/download/latest-mac.json"
