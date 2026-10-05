# My Screen

Look at your computer's screen from your phone, for example from another room to
check for new messages. It is **view-only**: the only input the phone can ever send
is the opt-in Space switch on the Mac (Ctrl+←/→), and that's off by default.

A small agent runs on the computer and serves a web page. You open that page in
Chrome on Android (or any browser) and add it to the home screen. There's no app to
install on the phone and no account to sign in to.

| Platform | Agent | Status |
|---|---|---|
| macOS 12.3+ (Intel + Apple silicon) | [`mac/`](mac/README.md) — Swift, ScreenCaptureKit, menu bar | written, not yet compiled |
| Windows | `desktop/` — planned | — |
| Linux | `desktop/` — planned | — |

## Repository layout

```
web/index.html       the phone viewer, embedded unchanged by every agent
docs/protocol.md     the HTTP API every agent implements + the update feed format
mac/                 macOS agent (build, install, release scripts; see mac/README.md)
release/             update-signing tool (Ed25519), shared by all platforms
VERSION              product version, shared by all platforms
update-public-key.txt  public half of the update-signing key (once generated)
```

A new platform only needs an agent that implements [`docs/protocol.md`](docs/protocol.md)
and serves `web/index.html`. The viewer and everything in it (zoom, multi-monitor
view, watch zones, snapshots) then work without any changes.

## Built to be light

Every agent follows the same rules, so an old, busy computer doesn't notice it:

- **Nothing runs while nobody looks.** Screen capture starts when the phone page is
  open and visible, and stops about 10 s after the phone screen turns off or you
  switch apps.
- **1 frame per second at most**, and only when pixels actually changed. The OS
  reports changed regions, so the agent never compares images itself.
- **Only the area you're looking at is sent.** The phone asks for its visible area
  at its own pixel size. The agent crops and scales it, then JPEG-encodes it once.
  Zooming in gives a sharp crop of that area, never a full 5K frame.
- **Changes elsewhere cost nothing.** A waiting phone is woken only when the
  changed region overlaps what it is showing.
- A static screen costs one tiny "nothing new" reply every 25 s.

## Using the viewer

1. On the computer, open the agent's menu → **Show QR Code…**, then scan it with
   the phone (same Wi-Fi).
2. In Chrome: ⋮ → **Add to Home screen**.
3. Pick a mode in the top bar:
   - **Screen** shows whole displays. With several monitors, each one is a
     **☑ checkbox**: tick two and you see both: **one below another
     when the phone is upright, side by side when it's sideways** (rotating
     re-arranges them). Every monitor is drawn at the same width (upright) or
     height (sideways), so a smaller monitor isn't shown smaller. Zoom and pan move over all of them together. Each monitor
     is fetched separately and only for the part that's on the phone, and a
     monitor that's out of view costs nothing. On the Mac, with *Allow Switching
     Spaces from Phone* on, **◀ / Space ▶** switch the virtual desktop.
   - **Window** shows a single window, picked from a list (app — title). The
     computer's screen doesn't change, and only that window is captured, which is
     lighter. The window keeps updating while it's covered.
4. On the phone:
   - **pinch** to zoom, **drag** to pan, **double-tap** to zoom in or back to fit
   - **single tap** shows or hides the top bar
   - top bar: **Screen/Window** mode, **displays** or **window picker**, **HD/Lite**
     (Lite = fewer pixels, more JPEG compression), **Fit**, **⛶** full screen,
     **🔔** watch zones, **📷** snapshot, **☀** keep screen on
   - the status shows `live`, or `changed 3m ago`, which is when your current view
     last changed
   - the zoom and position are remembered per set of displays, so if you always
     check the same corner (say, Slack), the next open lands right there. The last
     mode and window are remembered too.

### Watch zones 🔔

Tap 🔔 → **＋ Add**, then drag a rectangle over something to watch, such as an
unread badge or a chat list, and name it. When pixels inside a zone change, the
phone vibrates and chimes, the zone gets a blinking red outline, and 🔔 shows a
count. Opening 🔔 marks everything as seen. Zones can be switched on/off or
deleted there.

- Zones are watched while the page is open, including zones on a display or
  window you're not looking at right now. Use ☀ so the phone can lie on the table.
- Cost: each zone is a tiny long-poll (a thumbnail of at most 96 px). The agent
  only answers when that area was redrawn, and the phone compares thumbnails so a
  redraw that changes nothing doesn't alert. One alert per zone per 30 s at most.
- Sound starts working after your first tap on the page (browser rule).
- Zones are stored on the phone. Zones on a *window* stop working once that window
  is closed; window IDs aren't reused.
- Not when the phone is locked or the page is in the background. That would need
  push notifications, i.e. an Android app or HTTPS.

### Snapshot 📷

Saves exactly what's on the phone to Downloads as a PNG, at the computer's full
resolution, not the phone's. Several visible monitors become one image.

### Keep screen on ☀

Stops the phone from dimming while the page is open. Chrome's Wake Lock API only
works on HTTPS pages, so on the plain-HTTP LAN page the viewer plays a muted 2-pixel
video, as video calls do. It's released whenever the page is hidden.

## Security

The page is plain HTTP on your LAN, protected by a random 128-bit token in the link
(stored as a cookie after the first visit). Anyone on the same network who gets the
link can see your screen, so treat it like a password. To view from outside the
house, use Tailscale or another VPN rather than forwarding the port.

Updates are only installed when they carry a valid Ed25519 signature from the
project's key, wherever they were downloaded from; see
[`mac/README.md`](mac/README.md#updates) and [`docs/protocol.md`](docs/protocol.md#update-feed).
