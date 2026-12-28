# AGENTS.md — macOS agent

Read the root [`../AGENTS.md`](../AGENTS.md) first. This folder is the macOS agent: a
menu-bar app (`LSUIElement`), Swift, built with plain `swiftc` by `build.sh`. It
needs macOS 12.3+ (ScreenCaptureKit) and is universal (x86_64 + arm64 via `lipo`).
**Never compiled yet**; see the root file.

## Startup flow

`Sources/main.swift` → `NSApplication` (accessory) → `AppDelegate.applicationDidFinishLaunching`:
1. Request the Screen Recording permission, make sure an access token exists.
2. Create the status item (`EyeIcon`; visibility from `menuBarIconMode`) and a short
   menu rebuilt on every open (`menuNeedsUpdate`).
3. Wire `StreamHub.onWatchingChanged` → keep-display-awake assertion, and
   `ClientTracker.onChange` → blinking red eye + "install pending update when nobody
   is viewing".
4. `Updater.shared.start()` (hourly timer, first check after 120 s).
5. `PeekServer.start(port:)` → `HTTPServer` listens (default 8765).
6. Show the settings window on first run, or when opened by hand (not as a login
   item, detected in `applicationWillFinishLaunching`) while the icon is hidden.
   `applicationShouldHandleReopen` (launched again while running) also shows it.

## Files

| File | Role | Notes |
|---|---|---|
| `Sources/HTTPServer.swift` | Minimal HTTP/1.1 on Network.framework | GET only, keep-alive, 32 KB header limit. `HTTPRequest` carries `remoteAddress`. One serial queue `myscreen.http`. |
| `Sources/PeekServer.swift` | Routes + auth (implements `../docs/protocol.md`) | `AccessToken`, `Displays.list()` (main thread, NSScreen), `Windows.list()` (SCShareableContent), `LocalAddresses`, JSON types. |
| `Sources/StreamHub.swift` | Capture core | `StreamHub` owns one `SourceStream` per `CaptureSource` (`.display(id)` / `.window(id)`). Long-poll waiters, dirty-rect history, idle stop, `ImageEncoder` (CoreImage crop → Lanczos scale → JPEG/PNG). All state on queue `myscreen.capture`; encoding on `myscreen.encode`. |
| `Sources/ClientTracker.swift` | Connected devices by IP, 35 s timeout; device names in UserDefaults `deviceNames` | `touch()` is called for every authorized request. |
| `Sources/AppDelegate.swift` | Status item + hide modes (`MenuBarIconMode`), short menu, reopen handling, keep-awake (`IOPMAssertion`), and the shared actions both the menu and the window call (rename, QR, reset link, updates…) | Menu has `autoenablesItems = false`: set `isEnabled` explicitly. Call `updateIcon()` after state changes; it also refreshes the window. |
| `Sources/SettingsWindow.swift` | The settings window: status, phone link, options, updates, about, quit | Rebuilt from state on every `refresh()` (deferred + coalesced). Controls use closure `ActionTarget`s; the previous build is kept in `retired` so a control whose action is still running (modal alert) isn't freed. |
| `Sources/EyeIcon.swift` | Template idle eye; two pre-rendered red "laser" frames | The blink timer lives in AppDelegate (0.5 s, `.common` run-loop mode). |
| `Sources/Updater.swift` | Feed check, download, Ed25519 verify (CryptoKit), unzip (`ditto`), `codesign --verify`, self-replace via detached `/bin/sh` + relaunch | Own `URLSession` with 15 s request / 5 min resource timeouts. `UpdateSourcePicker` is the alert accessory view. |
| `Sources/SpaceSwitcher.swift` | Opt-in Ctrl+←/→ / Ctrl+1…9 via `CGEvent` | Needs the Accessibility permission. Off by default (`allowSpaceSwitching`). |
| `Sources/QRWindow.swift` | QR code of the phone link (`CIQRCodeGenerator`) | |
| `Info.plist` | Bundle `com.local.myscreen`; `SPGitHubFeedURL`, `SPUpdatePublicKey`; `SPUpdateFeedURL` optional | `build.sh` fills in the version and public key; the committed values are templates. |
| `build.sh` | `swiftc -O -target <arch>-apple-macos12.3` per arch → `lipo` → codesign | Copies `../web/index.html` into Resources. Signs with `MyScreen Local` or `ScreenSnap Local` (stable identity → TCC permission persists), else ad hoc. |
| `install.sh` | build + copy to /Applications + optional login item | |
| `release.sh` | build → `../dist/MyScreen-<v>-mac.zip/.dmg` + signed `latest-mac.json` | Refuses if `../update-public-key.txt` doesn't match the private key. |
| `setup-signing.sh` | Creates the self-signed code-signing identity | |

## Key invariants in StreamHub

- `changed(since:in:)` must never return false when something in the crop may have
  changed. Unknown dirty info, `after < historyFloor`, or `after == -1` all mean "changed".
  Dirty rects are tested in both pixel and point coordinates, because their unit is
  unverified.
- `seq` comes from `StreamHub.takeSeq()`: global, monotonic, shared by all sources.
- A stream is stopped and removed only when it has no waiters and no request for
  `idleTimeout` (10 s). Long-poll timeout is `pollTimeout` (25 s).
- `SCStreamConfiguration`: native pixel size, `minimumFrameInterval` = 1/`fps`
  (default 1), `showsCursor = false`, `queueDepth = 3`.
- Window capture keeps the size from stream start; a resized window is scaled until
  the stream restarts.

## UserDefaults (`com.local.myscreen`)

`port` (8765), `fps` (1), `menuBarIcon` (`always` | `whileViewed` | `never`), `launchedBefore`, `accessToken`, `keepDisplayAwake` (true),
`allowSpaceSwitching` (false), `deviceNames` ({ip: name}), `updateFeedURL`,
`updateCheckDaily` (false), `updateAutoInstall` (true), `updateLastCheck`.

## Unverified assumptions (check on a real Mac)

- The units of `SCStreamFrameInfo.dirtyRects` (pixels vs points). The code is
  defensive either way.
- Synthetic Ctrl+←/→ triggering Mission Control (flags include `.maskSecondaryFn`
  and `.maskNumericPad`).
- Windows on other Spaces still producing frames in Window mode.
- `kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString` and similar
  bridging compile as written.
