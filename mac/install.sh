#!/bin/bash
# Build My Screen and install it into /Applications (or ~/Applications).
# Run this on your Mac:
#
#   ./install.sh               # sign-setup (once), build, install, launch
#   ./install.sh --login       # ...and also start My Screen at login
#   ./install.sh --no-launch   # install without launching
#   ./install.sh --uninstall   # quit, remove the app and its login item
#
# Set INSTALL_DIR to override the destination folder.
set -euo pipefail

cd "$(dirname "$0")"

APP="My Screen.app"
NAME="My Screen"     # bundle / login-item name
BIN="MyScreen"        # executable = process name
BUNDLE_ID="com.local.myscreen"
IDENTITY="${CODESIGN_IDENTITY:-MyScreen Local}"

LAUNCH=1
LOGIN=0
UNINSTALL=0
for arg in "$@"; do
    case "$arg" in
        --login)     LOGIN=1 ;;
        --no-launch) LAUNCH=0 ;;
        --uninstall) UNINSTALL=1 ;;
        -h|--help)   sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (see --help)" >&2; exit 1 ;;
    esac
done

if [ "$(uname -s)" != "Darwin" ]; then
    echo "My Screen is a macOS app — run this on your Mac." >&2
    exit 1
fi

# Prefer /Applications; fall back to ~/Applications when it isn't writable.
if [ -z "${INSTALL_DIR:-}" ]; then
    if [ -w /Applications ]; then
        INSTALL_DIR="/Applications"
    else
        INSTALL_DIR="$HOME/Applications"
    fi
fi
DEST="$INSTALL_DIR/$APP"

quit_running() {
    if pgrep -x "$BIN" >/dev/null 2>&1; then
        echo "==> Quitting running $NAME"
        # Polite quit first so an in-progress recording is finalized.
        osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
        for _ in $(seq 1 20); do
            pgrep -x "$BIN" >/dev/null 2>&1 || return 0
            sleep 0.25
        done
        pkill -x "$BIN" 2>/dev/null || true
    fi
}

remove_login_item() {
    osascript -e "tell application \"System Events\" to delete (every login item whose name is \"$NAME\")" \
        >/dev/null 2>&1 || true
}

if [ "$UNINSTALL" -eq 1 ]; then
    quit_running
    remove_login_item
    for dir in /Applications "$HOME/Applications"; do
        if [ -d "$dir/$APP" ]; then
            echo "==> Removing $dir/$APP"
            rm -rf "$dir/$APP"
        fi
    done
    echo ""
    echo "Uninstalled. To also forget the Screen Recording grant:"
    echo "  tccutil reset ScreenRecording $BUNDLE_ID"
    echo "The '$IDENTITY' signing certificate stays in your login keychain"
    echo "(delete it in Keychain Access if you no longer want it)."
    exit 0
fi

# 1. Toolchain.
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
    echo "==> Xcode Command Line Tools are missing — starting the installer."
    xcode-select --install 2>/dev/null || true
    echo "    Finish that install, then re-run ./install.sh"
    exit 1
fi

# 2. Stable signing identity, so the Screen Recording permission persists.
# (ScreenSnap's identity from ../../screen_capture is reused when present.)
if ! security find-identity -v -p codesigning 2>/dev/null | grep -qE "$IDENTITY|ScreenSnap Local"; then
    echo "==> Creating signing identity '$IDENTITY' (one-time)"
    bash ./setup-signing.sh
fi

# 3. Build.
./build.sh

# 4. Install.
quit_running
echo "==> Installing to $DEST"
mkdir -p "$INSTALL_DIR"
rm -rf "$DEST"
ditto "$APP" "$DEST"
xattr -cr "$DEST" 2>/dev/null || true
codesign --verify --strict "$DEST"

# 5. Login item.
if [ "$LOGIN" -eq 1 ]; then
    echo "==> Adding login item (macOS may ask to let Terminal control System Events)"
    remove_login_item
    osascript -e "tell application \"System Events\" to make login item at end with properties {path:\"$DEST\", hidden:true}" \
        >/dev/null \
        || echo "    Could not add it — add $DEST in System Settings → General → Login Items."
fi

# 6. Launch.
if [ "$LAUNCH" -eq 1 ]; then
    echo "==> Launching $NAME"
    open "$DEST"
fi

echo ""
echo "Installed: $DEST"
echo "Look for the 👁 icon in the menu bar → Show QR Code… and scan it with your phone."
echo "On first launch, allow Screen Recording in System Settings → Privacy & Security,"
echo "then quit and relaunch My Screen."
