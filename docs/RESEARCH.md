# Iris — research and measurements

> Generated from the personal edition's program folder by the exporter (`export-work.sh`).
> Edits here are overwritten on the next sync: put work-edition notes in `docs/work/`.

## The island on the reference Mac (OLED MacBook Pro, Mac17,13, "More Space" 1800 × 1182 pt)
| Thing | Value | How measured |
|---|---|---|
| Safe-area band (camera housing) | x 865–935, 70 × 47.5 pt | `NSScreen.auxiliaryTopLeftArea/RightArea`, `safeAreaInsets.top` |
| Resting pill | 69 × 37.5 pt, top 9.5 pt | pixel scan of an owner screenshot (2026-12-06) |
| Hover pill (pointer on it) | 79.5 × 43 pt, top 7 pt, ~0.2 s to grow | 30 fps recording of the pill alone |
| Hover pill, pixel scan (Iris quit) | rows 6.5–50.0 pt (43.5 tall), x ≈ 100.5–179.5 of a 760-based capture (≈ 79 wide) | `screencapture -R 760,0,280,60` with the pointer warped onto the pill, column scan (2026-12-06, polish). The winged pill uses this; the plain-pill close morph still lands on 7 / 43 |
| Iris wings at rest / hovered | 9.5–47.0 / 6.5–50.0 pt, identical to macOS's pill in every column; hover follow ~80 ms (5 frames at 60 fps), no frame where the system pill shows | same captures + a 60 fps recording |
| Live activity (Screen Recording), compact | 130 × 40 pt at (830, 7) top-left | Accessibility |
| Live activity, expanded | 260 × 66 pt at (769, 7) | Accessibility |
| Iris wings at rest (I-19, island v2) | rows 14–94 px = 7…47 pt in the wing AND camera columns (live-activity geometry, 40 tall) | `screencapture -x -R 700,0,400,60`, column scan (2026-12-06 22:28) |
| Iris wings hovered | rows 13–100 px = 6.5…50 pt; camera column and wing column equal in every frame of a 60 fps hover in/out (~6 frames each way) | pointer posted onto the pill, 60 fps recording |
| Menu bar height | 54 pt | `visibleFrame` |

## Accessibility tree (MenuBarAgent, `com.apple.MenuBarAgent`)
- `AXWindow` id `ax-center-hud-window`, full screen. While a live activity shows it has one
  child `AXMenuBarItem` whose frame is the activity's pill. No child at rest.
- A second `AXMenuBarItem` (the expanded activity, 260 × 66) sits in the menu bar window.
- The resting pill and the hover pill are **not** in the tree.
- Requires Accessibility permission for Iris. Reading the whole tree is slow (~0.3 s, it stalled
  clicks); read only the hud window's children (cheap; sampled every 0.4 s).

## Displays, quiet signals (2026-12-07, iris-displays)
| Thing | Value | How measured |
|---|---|---|
| devMac menu bar / safe area | visibleFrame top 1128 of 1182 (54 pt bar), `safeAreaInsets.top` 47.5, aux left area 865 × 47.5 | `NSScreen` probe |
| Floating pill (I-90) | bar 24 → 56 × 17 at top 3; bar 54 → 69 × 37.5 at top 8 | `FloatingPillGeometry`, capture of Iris's window with `island-fake-notchless on` |
| Focus via AX | `AXExtrasMenuBar` of Control Center / SystemUIServer has no value on macOS 26; only third-party extras (Stats, Itsycal, Amphetamine, Drive) list | probe app, AX-trusted terminal |
| Focus via files | `~/Library/DoNotDisturb/DB` → "Operation not permitted" (TCC) | `ls` / `head` |
| Window owners on screen | Iris layer 101 (panel + catcher), MenuBarAgent 26, Window Server 24 (menu bar); window names need Screen Recording, owners/bounds/layers don't | `CGWindowListCopyWindowInfo` |
| Mic in use | CoreAudio default input `kAudioDevicePropertyDeviceIsRunningSomewhere`: no permission, no prompt | QuietMode probe |
| NSMenu from the accessory app | `popUp(positioning:at:in: nil)` with a SCREEN point works from the non-activating catcher; a point converted into the catcher view placed it above the screen (B-100) | captures of the menu window |

## Behaviour we found the hard way
- `NSPanel.isFloatingPanel = true` resets `level` to `.floating` (under the menu bar): set it first.
- macOS's island receives clicks above any window level we tried (`.screenSaver` included).
  When Iris is open and you click the pill, Iris only learns via losing key focus.
- Clicking or hovering the pill changes its shape (pressed / hover); folding into the resting
  shape then looks wrong. Hence the hover geometry and the "steady" live-activity filter.
- Setting a start state and an animated end state in the same run-loop turn merges them: the
  box jumped to full size. Render the start frame first (`DispatchQueue.main.async`), then animate.
- `NSLog` lines don't show in `log show/stream` here; use the file log (`~/Library/Logs/iris.log`).
- Pointer pushed to the top reports `y == screen.maxY`; `NSRect.contains` excludes it.
- A fully transparent window lets clicks through; the click catcher draws black at 2 % alpha.
- …but NOT when a `CAMetalLayer` covers it: the whole window takes clicks, alpha-0 pixels included
  (2026-12-07, probe app: a borderless `.popUpMenu` panel with a cleared Metal layer caught a CGEvent click on its
  transparent part; without the layer the window under it got the click). The island's ink covers its 1000-wide panel,
  so the panel now ignores mouse events outside the box (I-41, B-18).
- The AirDrop picker (`NSSharingService(.sendViaAirDrop).perform`) runs in-process as `SHKRemoteWindow` (key) +
  `SHKDimAndShadowWindow` + `SHKBlurWindow`, centered on the delegate's source window and at its level; with no source
  window it centers on screen. Closing those windows yourself sends no delegate callback (2026-12-07, probe app).
  Playback Position s, Duration ms, Track ID). Reading them needs no Automation permission.
- osascript prints AppleScript raw data as `«data tdtaFFD8…»` (type code, then hex): Music's artwork comes back that way.
- The pointer over an Iris window never reaches global mouse monitors; use a tracking area there.
- 60 fps `screencapture -v` of this 120 Hz display shows an occasional repeated frame even for a trivial
  animation (the wings' hover growth): one repeat per ~15 frames is capture cadence, not a hitch.
- Blurring two whole pages at once during a page switch, and zero-opacity `.shadow`s on every tile,
  cost real frames (island v2): fade/offset only, shadows only when visible.
- A `.modifier(active:identity:)` transition interpolates the modifier's *output* unless the modifier is
  `Animatable`; a custom fade curve needs `animatableData`.
- Swift Regex `\b` uses Unicode word boundaries: "Complete.Series" is one word. Replace dots first.

## Other apps (survey, 2026-12-06)
No public Mac island API (ActivityKit unavailable on macOS). Every notch/island app draws its
own black panel from the same NSScreen geometry; none integrates with the system's live
activities. Projects that enable the hidden system island patch MenuBarAgent with SIP off.
- Developer SDK notes: https://blakecrosley.com/blog/touch-on-mac-for-developers
- BMeet island (same 70 × 47.5 pt housing on this model): https://github.com/baakhoff/bmeet/issues/6
- paradoxiicalie/dynamic-island (screenSaver+5 level, aux-area geometry): https://github.com/paradoxiicalie/dynamic-island
- Notch app comparison (Boring Notch, NotchNook, Alcove…): https://favtray.com/blog/dynamic-island-for-mac-notch-apps
- System-island enabler (SIP off, not for us): https://github.com/igorb200828/Native-Mac-Island-TouchUI-Enabler

## Live-activity pill fitted by eye (2026-12-06)
Screenshots and Accessibility put macOS's live-activity pill at top 7 pt, 40 pt tall, but on
the OLED the owner saw Iris's pill sit wrong at that geometry. Matched by eye with
Settings › Island fit: **top 8.5 pt, height 40 pt** (bottom 48.5 pt). These are now the
defaults (`IrisSettings.defaultWingTop/Height`). Screenshots of the panel don't show the
difference, so re-fit by eye if the hardware or scaling ("More Space") changes.

## Ink rendering (2026-12-07, branch iris-ink)
  MetalToolchain` would add it). SwiftUI `ShaderLibrary` needs a precompiled `.metallib`, so Iris compiles its
  shader source at runtime with `MTLDevice.makeLibrary(source:)` (the OS ships that compiler; ~tens of ms once).
- **CAMetalLayer under an NSHostingView** works in the borderless non-activating panel; transparent pixels stay
  transparent (`isOpaque = false`, clear colour 0, premultiplied output). Masking the SwiftUI host with a
  `CAShapeLayer` and presenting Metal with `presentsWithTransaction = true` (commit → `waitUntilScheduled` →
  `present` inside the same `CATransaction`) keeps content and ink in the same frame.
- **CADisplayLink** (`NSView.displayLink(target:selector:)`, macOS 14+) at `CAFrameRateRange(80…120)` runs at
  120 Hz on the reference Mac. Paused when the physics settle: closed and Shelf-open idle are 0.0–0.1 % CPU (`top -pid`).
  Mid-animation 5–10 % CPU; most of the main-thread time in `tick` is `nextDrawable` / `waitUntilScheduled`
  back-pressure (blocking, not computing) and the CA commit (`sample Iris 3`).
- **Frame pacing**: Iris logs every animation episode (`ink: N frames in T s (fps), late, worst`) to iris.log.
  Final build: 121–123 fps while animating, 0 frames over 12.5 ms, worst 8.3 ms. `screencapture -v` of the
  120 Hz panel samples at ~60 fps with a regular 25 ms gap (its own cadence), so recordings can't show 120 Hz.
- **Headless frames**: `Iris --ink-frames <dir> [scenario…]` steps the physics at 120 Hz and renders with the
  same shader into an offscreen texture over a gray desk — the way to review shapes without putting test
  windows on the owner's screen (an on-screen gray backdrop panel was tried for recordings and removed).
- Physics lessons: a 600 → 60 pt shrink on a jelly spring (damping 0.5) undershoots past zero (the droplet
  blinked out); a spring follower lags by velocity × damping / k (~100 pt for drips chasing a fast edge);
  SDF smooth-min of two identical shapes inflates them by k/4 (use plain `min` where exact geometry matters,
  e.g. the winged pill). Owner rejected metaball goo, irregular splat lobes, glows and a liquid fill (I-23).
- **Quick Look from an accessory app**: `QLPreviewPanel.shared()` with our own data source, `makeKeyAndOrderFront`,
  `hidesOnDeactivate = false` shows over other apps; the island must ignore its own resign-key while it's up.
- The pill's centre is the camera housing (no pixels): anything meant to be seen "in the pill" must sit beside it
  (wings) or below it (the waiting droplet).
