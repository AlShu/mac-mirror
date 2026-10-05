# My Screen protocol

What every agent (macOS, Windows, Linux, …) implements so that the shared phone
viewer, [`web/index.html`](../web/index.html), works with it unchanged. The macOS
agent (`mac/Sources/PeekServer.swift`, `StreamHub.swift`) is the reference
implementation. Where this document and that code disagree, fix one of them.

**MUST / SHOULD** follow the usual meaning: MUST is needed for the viewer to work,
SHOULD is needed for the "light on CPU and traffic" behaviour.

## Transport

- Plain HTTP/1.1 on the LAN, default port **8765** (configurable). Agents SHOULD
  support keep-alive: the viewer keeps one long-poll open per visible source plus
  one per watch zone.
- Only `GET`. Anything else → `405`. Request bodies are never sent.
- Every response SHOULD carry `Cache-Control: no-store`.
- Error responses are `text/plain; charset=utf-8` with a short, human-readable
  message. The viewer shows that text to the user as-is.

## Access token

- The agent keeps one secret token (the reference agent: 128 random bits as 32 hex
  characters). The link it shows (QR code / copy) is `http://<host>:<port>/?t=<token>`.
- A request is authorized when its query has `t=<token>` **or** it carries the
  cookie `t=<token>`. Every other request MUST get `401` (all paths, including `/`).
- `GET /?t=<token>` sets the cookie so later API calls need no query token:
  `Set-Cookie: t=<token>; Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict`
- Resetting the token (agent menu) signs out every phone.
- **Connected devices:** every authorized request counts as activity of its
  client IP. The viewer re-polls at least every 25 s, so an agent SHOULD treat a
  client as gone after **35 s** without a request.

## Endpoints

### `GET /` — the viewer

Returns `web/index.html` byte for byte, as `text/html; charset=utf-8`.

### `GET /api/sources` — displays

```json
{
  "displays": [
    { "id": 1, "name": "Built-in Retina Display", "main": true,
      "width": 2880, "height": 1800,
      "x": 0, "y": 0, "pointWidth": 1440, "pointHeight": 900 }
  ],
  "spaceSwitching": false
}
```

| Field | Meaning |
|---|---|
| `id` | Stable numeric display ID, used as `d=` in `/api/frame`. |
| `name` | Shown on the display's checkbox in the viewer. |
| `width`, `height` | **Capture size in pixels**. Crops in `/api/frame` use this space. |
| `x`, `y`, `pointWidth`, `pointHeight` | Where the display sits in the OS display arrangement, in logical units (macOS points; on other OSes use the virtual-desktop coordinates). The viewer uses `x` (then `y`) to order ticked displays left to right; it stacks them by the phone's orientation, not by this arrangement. Any unit works as long as it is the same for all displays. |
| `main` | The primary display. The viewer selects it by default. |
| `spaceSwitching` | `true` only if `/api/space` is enabled right now. It controls whether the ◀ / ▶ buttons are shown. |

### `GET /api/windows` — windows for Window mode

```json
[ { "id": 4711, "app": "Telegram", "title": "Saved Messages",
    "width": 1600, "height": 1200, "onScreen": true } ]
```

- `id` is used as `win=` in `/api/frame`. It only needs to be valid while the window
  exists.
- `width`/`height` are an estimate in pixels. The real size comes back with every
  frame (`X-Source-Size`).
- `onScreen: false` means minimized, hidden, or on another virtual desktop. The
  viewer marks such windows.
- Agents SHOULD leave out system chrome (dock, menu bar, notification centre),
  tiny windows (under about 120×80 points), their own windows, and untitled
  off-screen helper windows. Sort by app, then title.

### `GET /api/frame` — an image of (part of) a source

| Param | Default | Meaning |
|---|---|---|
| `d` | main display | Display ID. |
| `win` | — | Window ID. When present, it takes precedence over `d`. |
| `after` | `-1` | Sequence number the client already has. `-1` means "send the current frame now". |
| `x`,`y`,`w`,`h` | whole source | Crop in source pixels, top-left origin. Used only if all four are present and `w`,`h` > 0. The agent clamps it to the source bounds. |
| `ow` | `1280` | Output width in pixels, clamped to 16…4096 (…8192 for PNG). **Never upscaled**: the output is at most the crop's own width. Height follows the aspect ratio. |
| `q` | `0.6` | JPEG quality, clamped to 0.2…0.95. |
| `fmt` | `jpeg` | `png` = lossless (snapshots). Snapshots send `after=-1`, `ow` = crop width. |

**Long-poll semantics**, which are the core of the "light" design:

1. If the source's latest frame is newer than `after` **and** something inside the
   requested crop changed since `after`, answer immediately.
2. Otherwise hold the request until such a change happens, at most **25 s**, then
   answer `204 No Content`. The viewer simply asks again.
3. `after=-1` always answers as soon as a frame exists. The first one may take a
   moment while capture starts.

"Changed inside the crop" uses the OS's dirty regions (macOS: `SCStreamFrameInfo.dirtyRects`;
Windows: DXGI `GetFrameDirtyRects`/move rects; X11: XDamage). If an agent can't tell
where a change happened, it treats every new frame as a change everywhere. That
is correct, just less efficient. An agent MAY wake a client too often, but MUST
never miss a change.

**Sequence numbers:** integers that only increase, unique across all sources of the
agent. Gaps are fine. They never decrease while the agent runs, so a client's
`after` from before a capture restart is simply older than every new frame.

**200 response:** body is `image/jpeg` (or `image/png`), headers:

| Header | Meaning |
|---|---|
| `X-Seq` | Sequence number of this frame. Send it back as `after`. |
| `X-Rect` | `x,y,w,h`: the crop actually used (after clamping), in source pixels. The viewer positions the image by this. |
| `X-Source-Size` | `w,h`: full source size in pixels right now. A window may have been resized, and the viewer adapts. |
| `X-Age-Ms` | How long ago this frame was captured. The viewer shows "changed 3m ago" from it. |

**Errors:** `401` bad/missing token; `503` + message for "no screen-recording
permission", "display/window not found (closed?)", capture failures, or an empty
crop. On repeated `503` for a window, the viewer reopens the window picker.

**Capture lifecycle (SHOULD):**
- Start capturing a source on its first request; stop it when it has had no
  waiting request for **10 s**.
- Cap capture at about 1 fps by default (configurable).
- Keep only the latest frame, uncompressed. Encode on demand, cropped and scaled
  as asked, and cache the last encoding so identical requests from several
  clients cost one encode.
- Don't capture the mouse pointer: it would only generate frames.

### `GET /api/space?to=<target>` — switch virtual desktop (optional)

`to` is `left`, `right` or `1`…`9`. Responses: `200 ok`; `400` bad target;
`403` + message when switching is turned off on the agent (it MUST be off by
default, since it's the only input sent to the computer); `503` + message when
the OS permission is missing. Agents without the feature return `404` and report
`"spaceSwitching": false`.

## What the viewer does with this

So that agent authors know which requests to expect:

- **Screen mode:** one tile per ticked display, stacked vertically (phone upright) or horizontally (phone sideways). For each tile on screen it
  long-polls `/api/frame` with the visible crop (+15 % margin) at the phone's
  pixel size, or without a crop while the whole display is visible. A tile scrolled
  out of view isn't polled.
- **Window mode:** the same with one window tile.
- **Watch zones:** one long-poll per zone, `ow` ≤ 96. The phone compares
  thumbnails itself.
- **Snapshot:** `fmt=png&after=-1` for each visible tile's exact visible crop.
- All polling stops when the page is hidden.

## Update feed

Each platform publishes its own feed next to its downloads: `latest-mac.json`,
`latest-windows.json`, `latest-linux.json`. Every file of every platform goes in
one folder (the project site's `/download/`, or a GitHub release).

```json
{
  "version": "1.1.0",
  "url": "MyScreen-1.1.0-mac.zip",
  "signature": "<base64 Ed25519 signature of the file at url>",
  "sha256": "<hex>",
  "minimumSystemVersion": "12.3",
  "notes": "What changed"
}
```

- `version`: dotted numbers, compared number by number (`1.10.0` > `1.9.2`).
  Missing parts count as 0. The same product version is used on all platforms
  ([`VERSION`](../VERSION)).
- `url`: absolute, or relative to the feed's own URL (resolved against the URL the
  agent requested, not a redirect target). This keeps a folder of files portable
  between hosts.
- `signature`: Ed25519 over the **exact bytes** of the downloaded file. It's the raw
  64-byte signature, base64-encoded. The public key is the raw 32-byte key,
  base64-encoded, in [`update-public-key.txt`](../update-public-key.txt), baked
  into every build. Make and use it with [`release/update-key.swift`](../release/update-key.swift)
  (`generate` / `public` / `sign <file>`); the private key never enters the repo.
- `minimumSystemVersion`: an agent on an older OS ignores the update.
- `sha256`, `notes`: informational. The signature is what protects the update.

An agent MUST NOT install an update unless the signature verifies with its built-in
key. It SHOULD also check that the package is the same app and is newer than
itself, and it SHOULD install only while no client is connected. Feed checks run
in the background with short timeouts. An unreachable server is a silent retry
later, never a blocked app.
