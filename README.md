# ScreenPeek

Look at your Mac's screen from your phone, for example from another room to check
for new messages. It is **view-only**: the only input the phone can ever send is
the opt-in Space switch (Ctrl+←/→), and that's off by default.

ScreenPeek is a small menu-bar app on the Mac. It serves a web page that you open in
Chrome on Android (or any browser) and add to the home screen. There's no app to
install on the phone and no account to sign in to.

## Built to be light

The Mac is old and already busy, so ScreenPeek does as little as possible:

- **Nothing runs while nobody looks.** Screen capture starts when the phone page is
  open and visible, and stops about 10 s after the phone screen turns off or you
  switch apps.
- **1 frame per second at most**, and only when pixels actually changed.
  WindowServer reports changes, so ScreenPeek never compares images itself.
- **Only the area you're looking at is sent.** The phone asks for its visible area
  at its own pixel size. The Mac crops and scales it, then JPEG-encodes it once.
  Zooming in gives a sharp crop of that area, never a full 5K frame.
- **Changes elsewhere cost nothing.** A waiting phone is woken only when the
  changed region overlaps what it is showing.
- A static screen costs one tiny "nothing new" reply every 25 s.

## Build & install (on the Mac)

You need macOS 12.3 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
./install.sh              # build (universal Intel+ARM), install to /Applications, launch
./install.sh --login      # ...and start at login
./install.sh --uninstall
```

Or run `./build.sh` and then `open ./ScreenPeek.app`. Use `ARCHS=x86_64 ./build.sh` to
build only the Intel slice, which is faster.

Signing works like ScreenSnap: a stable self-signed identity, so macOS remembers the
Screen Recording permission. If you already ran `../screen_capture/setup-signing.sh`,
its `ScreenSnap Local` identity is reused. Otherwise `./setup-signing.sh` creates
`ScreenPeek Local`.

On first launch, allow **Screen Recording** in System Settings → Privacy & Security,
then quit and relaunch. If the macOS firewall is on, allow incoming connections when
it asks.

## Use

1. Menu bar 👁 → **Show QR Code…**, then scan it with the phone (same Wi-Fi).
2. In Chrome: ⋮ → **Add to Home screen**.
3. Pick a mode in the top bar:
   - **Screen** shows whole displays. With several monitors, each one is a
     **☑ checkbox**: tick two and you see both side by side, arranged as in
     System Settings → Displays. Zoom and pan move over all of them together.
     Each monitor is fetched separately and only for the part that's on the
     phone, and a monitor that's out of view costs nothing. With *Allow Switching Spaces from Phone*
     on (see Menu), **◀ / Space ▶** switch the Mac's virtual desktop.
   - **Window** shows a single window, picked from a list (app — title). The Mac's
     screen doesn't change, and only that window is captured, which is lighter.
     The window keeps updating while it's covered. Windows on another Space are
     listed too, marked *other Space / hidden*. Whether macOS keeps refreshing
     those depends on the macOS version and the app, so check the "changed … ago"
     status.
4. On the phone:
   - **pinch** to zoom, **drag** to pan, **double-tap** to zoom in or back to fit
   - **single tap** shows or hides the top bar
   - top bar: **Screen/Window** mode, **displays** or **window picker**, **HD/Lite** (Lite = fewer pixels, more JPEG
     compression), **Fit**
   - the status shows `live`, or `changed 3m ago`, which is when your current view
     last changed
   - the zoom and position are remembered per display, so if you always check the
     same corner (say, Slack), the next open lands right there. The last mode and
     window are remembered too.

### Watch zones 🔔

Tap 🔔 → **＋ Add**, then drag a rectangle over something to watch, such as an
unread badge or a chat list, and name it. When pixels inside a zone change, the
phone vibrates and chimes, the zone gets a blinking red outline, and 🔔 shows a
count. Opening 🔔 marks everything as seen. Zones can be switched on/off or
deleted there.

- Zones are watched while the page is open, including zones on a display or
  window you're not looking at right now. Use ☀ so the phone can lie on the table.
- Cost: each zone is a tiny long-poll (a thumbnail of at most 96 px). The Mac only
  answers when that area was redrawn, and the phone compares thumbnails so a
  redraw that changes nothing doesn't alert. One alert per zone per 30 s at most.
- Sound starts working after your first tap on the page (browser rule).
- Zones are stored on the phone. Zones on a *window* stop working once that window
  is closed; window IDs aren't reused.
- Not when the phone is locked or the page is in the background. That would need
  push notifications, i.e. an Android app or HTTPS.

### Snapshot 📷

Saves exactly what's on the phone to Downloads as a PNG, at the Mac's full
resolution, not the phone's. Several visible monitors become one image.

### Keep screen on ☀

Stops the phone from dimming while the page is open. Chrome's Wake Lock API only
works on HTTPS pages, so on the plain-HTTP LAN page ScreenPeek plays a muted 2-pixel
video, as video calls do. It's released whenever the page is hidden.

On the Mac, the menu-bar 👁 turns into a **red laser eye with a blinking pupil**
while any device is connected. Hover it to see who is connected.

## Menu

- **Connected devices** lists every device that's viewing right now, by IP and
  when it connected. Each one has **Rename…** (e.g. "Kitchen phone"); names are
  remembered per IP. A device drops off the list ~35 s after its page closes or
  its screen turns off.
- **Copy link** puts the phone link for each network address on the clipboard
  (the `.local` name survives DHCP address changes, if your phone resolves it).
- **Keep Display Awake While Viewed** (on by default): a sleeping display produces
  no frames. This stops the display from idling to sleep while you watch. It does
  not wake a display that's already asleep, and it can't see past the lock screen.
- **Allow Switching Spaces from Phone** (off by default) enables the ◀ / ▶
  buttons. They post Ctrl+← / Ctrl+→, the Mission Control shortcuts, so the Mac
  really switches desktops. Needs the **Accessibility** permission; the menu shows
  a *Grant Accessibility Permission…* item until it's given.
- **Reset Link** makes a new secret token, which signs out every phone.

## Updates

Menu → **Check for Updates…**, plus **Update Settings**:

- **Check Once a Day** (on). There's no fixed clock time, because the Mac may be
  asleep then. Once an hour the app checks whether the last check is a day old;
  the first check comes 2 minutes after launch. A failed check is retried after
  about 3 hours.
- **Download and Install Automatically** (on). The update is downloaded and
  verified right away, but **installed only when no phone is connected**, so the
  app never restarts while you're watching. The app swaps itself and relaunches
  within a couple of seconds.
- **Update Source…** picks where to look: *Project website*
  (`https://mac-remote-screen.http200.shop/download/latest.json`), *GitHub
  releases* (set `SPGitHubFeedURL` in `Info.plist` once the repo is published),
  *This Mac* (`http://localhost:8000/latest.json`), or any URL.

### Trust: signatures, not hosts

The source only tells the app *what* to download. The app installs a zip only
when its **Ed25519 signature** matches the public key built into the app
(`update-public-key.txt`, committed). Its bundle ID must be the same, its version
must be newer, and its code signature must be intact. A mirror or a compromised
server can't push anything else. A fork makes its own key pair.

A build without `update-public-key.txt` still checks for updates, but only offers
to open the download.

### Making a release (maintainer, on a Mac)

```bash
swift scripts/update-key.swift generate > update-public-key.txt   # once; back up ~/.config/screenpeek/
echo 1.1.0 > VERSION
NOTES="What changed" ./release.sh
```

`dist/` then has `ScreenPeek-1.1.0.zip` (for the updater), `latest.json` (the
feed), `ScreenPeek-1.1.0.dmg` + `ScreenPeek.dmg` (for people), and
`version.txt`. Upload all of it to one folder: the site's `/download/`, or a
GitHub release, where `releases/latest/download/latest.json` always points at the
newest one. To test locally, run `(cd dist && python3 -m http.server 8000)` and pick
*This Mac* as the source.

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

## Security

The page is plain HTTP on your LAN, protected by a random 128-bit token in the link
(stored as a cookie after the first visit). Anyone on the same network who gets the
link can see your screen, so treat it like a password. To view from outside the
house, use Tailscale or another VPN rather than forwarding the port.

## Limits

- **Spaces (virtual desktops):** Screen mode only sees the Space that is showing.
  Either switch Spaces with ◀ / ▶, or use Window mode.
- Window mode keeps the size the window had when viewing started. After resizing
  the window, re-pick it (or wait about 10 s with the phone off) to get a fresh size.
- When the Mac is **locked** or the display is **asleep**, you see the lock screen
  or the last frame.

## How it works

| File | What |
|---|---|
| `Sources/StreamHub.swift` | ScreenCaptureKit stream per display or window, started on demand and stopped when idle. Keeps the last frame and its dirty rects, and crops, scales and encodes to JPEG on request. |
| `Sources/HTTPServer.swift` | Minimal HTTP/1.1 server on Network.framework (keep-alive, GET only). |
| `Sources/PeekServer.swift` | Routes and token check: `/`, `/api/sources`, `/api/windows`, `/api/frame`, `/api/space`. |
| `Resources/index.html` | The phone viewer: long-poll loop, pinch/pan, layers. |
| `Sources/SpaceSwitcher.swift` | Opt-in Ctrl+←/→ (Mission Control) via CGEvent. |
| `Sources/AppDelegate.swift` | Menu bar, keep-awake assertion, update menu. |
| `Sources/Updater.swift` | Daily check, download, Ed25519 verification, self-replace + relaunch. |
| `Sources/ClientTracker.swift` | Connected devices by IP, their names. |
| `Sources/EyeIcon.swift` | Menu-bar eye (red, blinking while viewed). |
| `release.sh`, `scripts/update-key.swift` | Signed release packaging. |
| `Sources/QRWindow.swift` | QR code window. |

The client calls `GET /api/frame?d=<display>` (or `win=<windowID>`) `&after=<seq>&x&y&w&h&ow&q`. The server
answers right away when the area changed after `seq`. Otherwise it holds the request
for up to 25 s and replies `204`. Each JPEG carries `X-Seq`, `X-Rect` (where it goes,
in source pixels), `X-Source-Size` and `X-Age-Ms`.
