# AGENTS.md — My Screen

Orientation for coding agents. Read this first, then the AGENTS.md of the folder
you work in ([`mac/AGENTS.md`](mac/AGENTS.md), [`web/AGENTS.md`](web/AGENTS.md)).

## What this is

My Screen lets you **look at a computer's screen from a phone** on the same LAN,
for example to check for new messages from another room. An *agent* on the computer
serves a web page (*the viewer*) plus a small HTTP API; the phone opens the page in
a browser. **View-only**: the only input that ever goes to the computer is an
opt-in, off-by-default "switch virtual desktop" key press.

The project is meant to become open source. A macOS agent exists; Windows and Linux
agents are planned (likely one Rust codebase in `desktop/`).

## Current state (keep this section up to date)

- The macOS agent (Swift) and the viewer are fully written, but **the Swift code has
  never been compiled**: it was developed on a Linux machine without a Swift/macOS
  toolchain. Expect compile errors on the first Mac build. Don't claim Swift changes
  work unless they were built on a Mac.
- The viewer's JavaScript has only been syntax-checked, not run on a phone.
- Update server `mac-remote-screen.http200.shop` resolves but serves a self-signed
  TLS certificate. macOS will reject it until it has a real certificate.
- `update-public-key.txt` doesn't exist yet. The maintainer creates it with
  `swift release/update-key.swift generate > update-public-key.txt`.
- GitHub repo not published yet: `SPGitHubFeedURL` in `mac/Info.plist` still
  contains the placeholder `OWNER`, which hides that update source.

## Layout and entry points

```
AGENTS.md, README.md   overview (README = for humans; usage of the viewer)
VERSION                product version, shared by all platforms (e.g. 1.0.0)
docs/protocol.md       THE CONTRACT: HTTP API every agent implements + update feed format
web/index.html         the phone viewer: one self-contained HTML file, no build step
                       entry: the async init() IIFE at the bottom of its <script>
mac/                   macOS agent (Swift, menu-bar app, no Xcode project)
  Sources/main.swift     entry: NSApplication, accessory policy → AppDelegate
  Sources/AppDelegate.swift  applicationDidFinishLaunching wires everything up
  build.sh               swiftc → universal My Screen.app (embeds ../web/index.html)
  install.sh / release.sh / setup-signing.sh
site/                  marketing website (Pug + Sass, static); see site/AGENTS.md
release/update-key.swift   Ed25519 key tool for signing updates (generate|public|sign)
dist/                  release output (gitignored), shared by all platforms
```

## How the pieces fit

```
phone browser ──GET /?t=TOKEN──▶ agent serves web/index.html (sets cookie t=TOKEN)
viewer ──GET /api/sources, /api/windows──▶ list displays (with arrangement) / windows
viewer ──GET /api/frame?d|win&after&x,y,w,h&ow&q──▶ long-poll, ≤25 s, 204 if nothing new
       ◀── JPEG of just the requested crop + X-Seq, X-Rect, X-Source-Size, X-Age-Ms
agent: OS capture API (1 fps max, only while polled) → latest frame + dirty rects
       → wake a poll only if a dirty rect overlaps its crop → crop/scale/encode on demand
```

The full contract is in [`docs/protocol.md`](docs/protocol.md). Any agent that
implements it gets the whole viewer for free: multi-monitor canvas, zoom, watch
zones, snapshots.

## Design rules (don't break these)

1. **Light on CPU and traffic** is the top requirement; the target Mac is old and
   busy. Capture only while a phone polls, and stop about 10 s after. Cap at about 1 fps.
   Never compare images on the agent; use the OS's dirty regions. Encode only the
   requested crop at the requested size, never upscaled. No polling loops on the
   agent, and no work while idle.
2. **Never miss a change.** Waking a client too often is acceptable; missing a
   change isn't. Dirty-rect tests are deliberately conservative.
3. **View-only by default.** Anything that sends input to the computer must be opt-in
   and off by default, like `/api/space`.
4. **The viewer is shared and served unchanged** by every agent. A feature that
   needs agent support goes into `docs/protocol.md` first. Keep the viewer working
   against agents that don't support optional features.
5. **No dependencies.** The Mac agent builds with plain `swiftc` + system frameworks
   (no Xcode project, no SwiftPM, no Sparkle). The viewer is vanilla JS/CSS in one
   file, with no build step and no CDN.
6. **Never block on the network.** Update checks are asynchronous, use short
   timeouts, and retry silently later. Screen viewing never depends on the updater.
7. **Updates are trusted by signature, not by host.** Install only Ed25519-signed
   packages that match the key baked into the build. Never ship or commit the
   private key; it lives in `~/.config/myscreen/`.

## Verifying changes

- **Viewer (any OS):** syntax check, which works with old Node too. Avoid syntax
  newer than about ES2019, such as `?.` and `??`, so this check keeps working:
  ```bash
  node -e "const t=require('fs').readFileSync('web/index.html','utf8');new Function(t.split('<script>')[1].split('</script>')[0]);console.log('js ok')"
  ```
- **Shell scripts:** `bash -n mac/*.sh`.
- **Swift:** macOS only: `cd mac && ARCHS=x86_64 ./build.sh` (faster), or
  `./install.sh`. On Linux you can't compile it. Re-read the code carefully
  instead and say plainly that it's untested.
- There are no automated tests yet.

## Conventions

- Match the surrounding style: comments explain *why* (constraints, OS quirks),
  not what. Swift uses `guard let self = self` (no 5.7 shorthand), `final class`,
  and small enums as namespaces. JS uses `const $ = id => …`, plain functions, and
  module-level state with comments.
- Paths in Mac scripts are relative to `mac/` (`../VERSION`, `../web/index.html`).
- Release artifacts carry a platform suffix (`MyScreen-<v>-mac.zip`,
  `latest-mac.json`), so all platforms can share one `dist/` / download folder.
- Bump `VERSION` for releases. Builds take the build number from the git
  commit count.
- Keep `README.md` (humans), `mac/README.md`, `docs/protocol.md` and these
  AGENTS.md files in sync with behaviour changes.
- Related sibling project: `../screen_capture` (ScreenSnap, a screenshot +
  annotation tool by the same author). The build setup and signing approach were
  copied from it, and its signing identity `ScreenSnap Local` is reused.
- Git: `origin` is a local bare repo at `/mnt/big/repos/screen-mirror/`, branch
  `master`. Commit or push only when asked.
