# AGENTS.md — phone viewer

Read the root [`../AGENTS.md`](../AGENTS.md) first. `index.html` is the whole viewer:
CSS, markup and one `<script>`, vanilla JS, no build step, no external resources.
Every agent embeds this file unchanged and serves it at `/`. It talks to the agent
only through the API in [`../docs/protocol.md`](../docs/protocol.md).

Target: Chrome on Android over **plain HTTP**, so there's no secure context. That
means no Wake Lock API, Notifications, Web Share, service worker or clipboard writes.
Don't depend on them without a fallback. Keep the syntax at about ES2019 (no `?.` /
`??`) so the Node syntax check in the root AGENTS.md works.

## Script sections (search for `// ---------- <name>`)

| Section | What |
|---|---|
| (top) | `$`, `sleep`, `store` (localStorage with try/catch), `Layer` (two `<img>` double buffer: decode, then swap, so there's no flicker), global state |
| `tiles` | `setTiles(specs)` builds the canvas. A tile = one display (Screen mode) or one window. `screenSpecs()` stacks ticked displays vertically in portrait and horizontally in landscape (ordered by their `x`, `DISPLAY_GAP` apart), each scaled to a common width (portrait) / height (landscape) keeping its aspect ratio, so tiles differ in `k`; rotating rebuilds the tiles. `adoptSize()` follows `X-Source-Size`. |
| `view geometry` | One transform for the whole canvas: `screen = canvas * s + (tx,ty)`. `normView/applyNorm` keep zoom/center independent of viewport size (rotation, saved per tile set in `view:<keys>`). `wanted(t)` decides what to request for a tile (null = off screen, `full`, or a crop + 15 % margin, at phone pixel size). |
| `networking` | `fetchFrame()`; `tileLoop()` (per-tile long-poll: base layer once, then base when fully visible, detail crop when zoomed); `startPolling/stopPolling/restartPolling` (one AbortController for all tiles); `viewChanged()` (debounced, restarts only if some tile needs a different crop). |
| `sources` | `loadSources()`, Screen/Window mode, display checkboxes (`selected`, ≥ 1 always), `selectWindow()`. |
| `window picker` | Full-screen list from `/api/windows`. |
| `UI` | Messages (`setMessage`, `flash`), status dot / "changed 3m ago", top bar (`renderBar`), HD/Lite, Fit, full screen. |
| `watch zones` | Zones in localStorage `zones` (source key + rect in source pixels). One long-poll per enabled zone (`ow` ≤ 96), compared as 24×24 grayscale thumbnails; alert = vibrate + WebAudio chime + red outline + badge, at most every 30 s per zone. Drawing mode hijacks the next drag. |
| `snapshot` | `fmt=png`, exact visible crop per tile, composited on a canvas at the sharpest tile's resolution, downloaded as PNG. |
| `keep the phone's screen on` | Wake Lock if secure context, else a muted 2-px `<video>` playing a `canvas.captureStream(1)`. |
| `gestures` | Pointer events: pinch/pan (`anchorGesture` keeps the point under the fingers fixed), tap/double-tap (1:1 source px per device px, or back to fit), wheel, resize; `visibilitychange` stops all polling; `init()` IIFE at the end. |

## Rules specific to the viewer

- **Traffic is the budget.** Don't add requests that fire while nothing changes.
  Tiles off screen aren't polled, and everything stops when the page is hidden.
- Every async loop checks `polling !== ctl` (or `zonePolling !== ctl`) after each
  `await` and quits. Keep that pattern when adding awaits.
- Coordinates: **canvas units** (display points, or window pixels) for layout and
  the view transform, **source pixels** for anything sent to the agent. Convert
  with `k = t.pxW / t.rect.w` and `place(t, rect)`.
- localStorage keys: `mode`, `displays`, `window`, `lite`, `awake`, `zones`,
  `view:<tile keys>:p|l` (per orientation). Reads and writes go through `store`, because storage can
  throw in private mode.
- New features that need the agent: add them to `docs/protocol.md` as optional, and
  keep working (feature hidden) against agents that don't support them, the way
  `spaceSwitching` does.
