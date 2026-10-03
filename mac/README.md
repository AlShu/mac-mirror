# ScreenPeek for macOS

The macOS agent: a menu-bar app (Swift, no dependencies) that captures with
ScreenCaptureKit and serves the phone viewer from [`../web/index.html`](../web/index.html).
For what the viewer does, see the [main README](../README.md); for the API, see
[`../docs/protocol.md`](../docs/protocol.md).

All commands below run from this `mac/` folder.

## Build & install

You need macOS 12.3 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
./install.sh              # build (universal Intel+ARM), install to /Applications, launch
./install.sh --login      # ...and start at login
./install.sh --uninstall
```

Or run `./build.sh` and then `open ./ScreenPeek.app`. Use `ARCHS=x86_64 ./build.sh` to
build only the Intel slice, which is faster. The build takes its version from
`../VERSION` and embeds `../web/index.html` and `../update-public-key.txt`.

Signing works like ScreenSnap: a stable self-signed identity, so macOS remembers the
Screen Recording permission. If you already ran `../../screen_capture/setup-signing.sh`,
its `ScreenSnap Local` identity is reused. Otherwise `./setup-signing.sh` creates
`ScreenPeek Local`.

On first launch, allow **Screen Recording** in System Settings → Privacy & Security,
then quit and relaunch. If the macOS firewall is on, allow incoming connections when
it asks.

## Menu

The menu-bar 👁 turns into a **red laser eye with a blinking pupil** while any
device is connected. Hover it to see who is connected.

- **Connected devices** lists every device that's viewing right now, by IP and
  when it connected. Each one has **Rename…** (e.g. "Kitchen phone"); names are
  remembered per IP. A device drops off the list ~35 s after its page closes or
  its screen turns off.
- **Copy link** puts the phone link for each network address on the clipboard
  (the `.local` name survives DHCP address changes, if your phone resolves it).
  **Show QR Code…** shows the same link as a QR code.
- **Keep Display Awake While Viewed** (on by default): a sleeping display produces
  no frames. This stops the display from idling to sleep while you watch. It does
  not wake a display that's already asleep, and it can't see past the lock screen.
- **Allow Switching Spaces from Phone** (off by default) enables the ◀ / ▶
  buttons. They post Ctrl+← / Ctrl+→, the Mission Control shortcuts, so the Mac
  really switches desktops. Needs the **Accessibility** permission; the menu shows
  a *Grant Accessibility Permission…* item until it's given.
- **Reset Link** makes a new secret token, which signs out every phone.
- **Version** line at the bottom, with when updates were last checked.

## Updates

Menu → **Check for Updates…**, plus **Update Settings**:

- **Check Once a Day** (on). There's no fixed clock time, because the Mac may be
  asleep then. Once an hour the app checks whether the last check is a day old;
  the first check comes 2 minutes after launch. A failed check is retried after
  about 3 hours. Checks time out after 15 s and never block the app.
- **Download and Install Automatically** (on). The update is downloaded and
  verified right away, but **installed only when no phone is connected**, so the
  app never restarts while you're watching. The app swaps itself and relaunches
  within a couple of seconds.
- **Update Source…** picks where to look: *Project website*
  (`https://mac-remote-screen.http200.shop/download/latest-mac.json`), *GitHub
  releases* (set `SPGitHubFeedURL` in `Info.plist` once the repo is published),
  *This Mac* (`http://localhost:8000/latest-mac.json`), or any URL.

### Trust: signatures, not hosts

The source only tells the app *what* to download. The app installs a zip only
when its **Ed25519 signature** matches the public key built into the app
(`../update-public-key.txt`, committed). Its bundle ID must be the same, its version
must be newer, and its code signature must be intact. A mirror or a compromised
server can't push anything else. A fork makes its own key pair.

A build without `update-public-key.txt` still checks for updates, but only offers
to open the download.

### Making a release (maintainer, on a Mac)

```bash
# once, from the repo root; back up ~/.config/screenpeek/
swift release/update-key.swift generate > update-public-key.txt

echo 1.1.0 > ../VERSION
NOTES="What changed" ./release.sh
```

`../dist/` then has `ScreenPeek-1.1.0-mac.zip` (for the updater), `latest-mac.json`
(the feed), `ScreenPeek-1.1.0-mac.dmg` + `ScreenPeek-mac.dmg` (for people), and
`version.txt`. Other platforms' release scripts add their files to the same folder.
Upload all of it to one place: the site's `/download/`, or a GitHub release, where
`releases/latest/download/latest-mac.json` always points at the newest one. To test
locally, run `(cd ../dist && python3 -m http.server 8000)` and pick *This Mac* as
the source.

The app is universal (Intel + Apple silicon), so one file serves both; there are
no `-intel`/`-arm` variants.

Notes:
- The site needs a **real TLS certificate** (e.g. Let's Encrypt). macOS rejects
  self-signed HTTPS.
- Releases are signed with the maintainer's self-signed code-signing identity,
  not an Apple Developer ID. A downloaded **DMG** therefore needs right-click →
  Open the first time, because Gatekeeper doesn't know it. Updates installed by
  the app itself aren't affected.
- macOS ties the Screen Recording permission to the code signature. Switching
  from a self-built copy to an official release (or back) asks for the
  permission once more. Updates between official releases keep it.

## Settings (Terminal)

```bash
defaults write com.local.screenpeek port 9000   # default 8765
defaults write com.local.screenpeek fps 2       # max capture rate, default 1
```

Quit and relaunch after changing them.

## Limits

- **Spaces (virtual desktops):** Screen mode only sees the Space that is showing.
  Either switch Spaces with ◀ / ▶, or use Window mode.
- **Windows on another Space** are listed in Window mode (marked *other Space /
  hidden*). Whether macOS keeps refreshing them depends on the macOS version and the
  app, so check the "changed … ago" status.
- Window mode keeps the size the window had when viewing started. After resizing
  the window, re-pick it (or wait about 10 s with the phone off) to get a fresh size.
- When the Mac is **locked** or the display is **asleep**, you see the lock screen
  or the last frame.

## Source files

| File | What |
|---|---|
| `Sources/StreamHub.swift` | ScreenCaptureKit stream per display or window, started on demand and stopped when idle. Keeps the last frame and its dirty rects, and crops, scales and encodes (JPEG, or PNG for snapshots) on request. |
| `Sources/HTTPServer.swift` | Minimal HTTP/1.1 server on Network.framework (keep-alive, GET only). |
| `Sources/PeekServer.swift` | Routes and token check; implements [`docs/protocol.md`](../docs/protocol.md). |
| `Sources/SpaceSwitcher.swift` | Opt-in Ctrl+←/→ (Mission Control) via CGEvent. |
| `Sources/AppDelegate.swift` | Menu bar, keep-awake assertion, update menu. |
| `Sources/Updater.swift` | Daily check, download, Ed25519 verification, self-replace + relaunch. |
| `Sources/ClientTracker.swift` | Connected devices by IP, their names. |
| `Sources/EyeIcon.swift` | Menu-bar eye (red, blinking while viewed). |
| `Sources/QRWindow.swift` | QR code window. |
| `build.sh`, `install.sh`, `setup-signing.sh`, `release.sh` | Build, install, signing identity, signed release packaging. |
