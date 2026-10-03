#!/bin/bash
# Build ScreenPeek.app from source on a Mac (Intel or Apple silicon).
# Requires: Xcode Command Line Tools (xcode-select --install).
#
#   ./build.sh                 # universal binary (x86_64 + arm64)
#   ARCHS=x86_64 ./build.sh    # only one architecture (faster)
set -euo pipefail

cd "$(dirname "$0")"

APP="ScreenPeek.app"
BIN="ScreenPeek"
MIN_MACOS="12.3"   # ScreenCaptureKit
ARCHS="${ARCHS:-x86_64 arm64}"

echo "==> Cleaning previous build"
rm -rf "$APP" build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build
cp Info.plist "$APP/Contents/Info.plist"

# Version from ../VERSION (shared by all platforms); build number from the git history (or BUILD_NUMBER).
PLIST="$APP/Contents/Info.plist"
VERSION="$(tr -d ' \n' < ../VERSION)"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
echo "==> Version $VERSION ($BUILD_NUMBER)"

# Public half of the update-signing key: lets the app verify downloaded updates.
if [ -s ../update-public-key.txt ]; then
    /usr/libexec/PlistBuddy -c "Set :SPUpdatePublicKey $(tr -d ' \n' < ../update-public-key.txt)" "$PLIST"
else
    echo "==> No ../update-public-key.txt — this build can check for updates but not install them"
fi
cp ../web/index.html "$APP/Contents/Resources/"

SLICES=()
for arch in $ARCHS; do
    echo "==> Compiling Swift sources ($arch)"
    swiftc -O \
        -target "$arch-apple-macos$MIN_MACOS" \
        -o "build/$BIN-$arch" \
        Sources/*.swift \
        -framework Cocoa \
        -framework ScreenCaptureKit \
        -framework CoreMedia \
        -framework CoreImage \
        -framework IOKit \
        -framework Network \
        -framework Security \
        -framework CryptoKit \
        -framework SystemConfiguration
    SLICES+=("build/$BIN-$arch")
done
lipo -create -output "$APP/Contents/MacOS/$BIN" "${SLICES[@]}"
chmod +x "$APP/Contents/MacOS/$BIN"
rm -rf build

# A stable (self-signed) identity is required for macOS to REMEMBER the Screen
# Recording permission; ad-hoc signing re-prompts after every rebuild. The
# "ScreenSnap Local" identity from ../../screen_capture works just as well.
SIGN_ID="-"
for id in ${CODESIGN_IDENTITY:+"$CODESIGN_IDENTITY"} "ScreenPeek Local" "ScreenSnap Local"; do
    if security find-identity -v -p codesigning 2>/dev/null | grep -q "$id"; then
        SIGN_ID="$id"
        break
    fi
done
if [ "$SIGN_ID" = "-" ]; then
    echo "==> No stable identity found — signing AD-HOC."
    echo "    (Screen Recording permission will NOT persist. Run ./setup-signing.sh to fix.)"
else
    echo "==> Signing with identity: $SIGN_ID"
fi
codesign --force --identifier com.local.screenpeek --sign "$SIGN_ID" "$APP"
codesign --verify --strict --verbose=2 "$APP"
xattr -cr "$APP" 2>/dev/null || true

echo ""
lipo -info "$APP/Contents/MacOS/$BIN"
echo "Done. Launch with:  open ./$APP"
