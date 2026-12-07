# CLAUDE.md — Iris (work edition)

You're working on Iris, a native macOS overlay (Swift 6.2, AppKit windows + SwiftUI content, macOS 26+).
Read README.md first (build, layout, what's missing, where work-only code goes). The owner is a senior
engineer: be direct, keep answers short, verify before claiming.

## Ground rules

- **Most files are exported from the personal edition** and listed in `.export-manifest`. New work-only code
  goes in `Sources/Iris/Work/`, `Tests/IrisTests/Work/`, `docs/work/`. Keep edits to exported files small and
  say so in the commit message; they're merged against future syncs.
- **No network.** Nothing in this edition calls out: no URLSession, sockets, analytics, crash reporters,
  update checks, remote models or remote fonts. Apple frameworks only (Vision, Speech with on-device
  recognition, FoundationModels, PDFKit, AVFoundation, ImageIO, CoreImage). A new dependency or entitlement
  needs the owner's OK.
- **Privacy defaults are conservative**: clipboard history off until enabled; likely secrets never stored;
  password-manager copies never read; Screen Recording only for Capture.
- **Never overwrite or move a user's original by accident.**
  - The Shelf never copies files: an item is a reference (path + bookmark) to the original. Removing an
    item never touches the original. Only files Iris makes (tool outputs) live in Iris's folder.
  - The Shelf is duplicate-proof: the same file (by real path, following moves), link or text is never added
    twice; the existing item moves to the front.
  - Tools never overwrite: outputs go next to the original under a free name (`photo (1600px).jpg`), via
    `moveItem` (which never replaces), or into Iris's folder + the Shelf. Inputs are only read. The two
    in-place tools (batch rename, new folder) are undoable.
  - Destructive actions register with `UndoCenter` (⌘Z, the Undo capsule).
- Commit when asked; small commits; `swift build && swift test` green before every commit.

## Architecture

- `App/AppDelegate.swift` wires everything: `SidebarController`, `IslandController`, `HotEdges`,
  `HotKeyCenter`, `LifecycleApp`, `ControlChannel` (iris-ctl), Capture, the clipboard features.
- `Core/IrisCore.swift`: `IrisCore.shared` holds `IrisSettings`, `Capabilities` (which features exist; the
  place to gate a page, a Settings pane or an action instead of `#if`) and the `IrisPersistence` in use.
- `Core/Persistence.swift`: **the storage seam.** `IrisPersistence` (load/save Codable by key) with
  `JSONFilePersistence` (default, Application Support, 0600) and `InMemoryPersistence` (tests).
  `OutcomeLog` already uses it. **TODO(SQLiteStore)** is marked there.
- `Services/Contracts.swift`: the shared value types (`DropPayload`, `ShelfItem`, `ClipItem`,
  `ActionResult`…) and `IrisServices` (drag watcher, Shelf, job queue, clipboard, actions, outcomes).
- `Services/Tools/`: the Tools engine. A tool is a value (`IrisTool`: id, accepted kinds, options with
  defaults, async `run` writing into a private work folder). `ToolEngine` runs it, places outputs, cancels,
  cleans up, mirrors long jobs as rows (`TransferQueue`, now only local job rows). `ToolRegistry.all` lists
  them. Some tools shell out to Homebrew binaries (ffmpeg, magick, exiftool); missing ones show
  "needs …" instead of a broken button. Replacing them with frameworks is in docs/PLAN.md §5.
- `Services/Actions/`: one action vocabulary (`IrisActionSpec`) for instant actions (modifier held while
  dropping on the droplet) and watched folders (`Services/Automation/`). `IrisActions` routes island drops
  (Shelf, Convert).
- `Services/Ask/`: plain words → an on-device plan (FoundationModels) of existing tools → one pipeline.
- `Services/Capture/` + `Island/Capture*`: area / window / screen / scrolling capture, result card, markup.
- `Island/`: `Island.swift` (model + controller + view), `IslandFeatures.swift` (handlers, drags, notices,
  keys), `IslandPages.swift` (Shelf · Tools · Clipboard, tab bar), `Ink/` (the Metal renderer and physics),
  `Wings.swift`, `Notices.swift`, `QuietMode.swift`, `FloatingPill*.swift` (displays without a camera),
  `ShelfQuickLook.swift`, `PillMenu.swift`.
- `App/IrisPrefs.swift`: **every UserDefaults key** has an entry (type, default, pane, label). A test fails if
  a key in `Sources/` isn't registered. Settings window: `App/Settings/`.

## The island: geometry is measured, not derived

These numbers came from pixel scans of screenshots, 60 fps recordings and the Accessibility tree on a
MacBook Pro with a camera housing ("More Space", 1800 × 1182 pt). Details: docs/RESEARCH.md.
- Safe-area band (housing): 70 × 47.5 pt (`NSScreen.auxiliaryTopLeftArea/RightArea`, `safeAreaInsets.top`).
- The visible system pill at rest: 69 × 37.5 pt, top 9.5 pt. Under the pointer macOS grows it to about
  79.5 × 43 pt at top 7 (rows 6.5–50.0 pt), in ~0.2 s, whenever the pointer is anywhere in the menu bar.
- Iris's winged pill matches macOS's live-activity pill: top 8.5 pt, 40 pt tall by default (tuned by eye in
  Settings › Island › Fit). Hovered, it takes the union with the hover pill.
- A system live activity owns the pill (MenuBarAgent's `ax-center-hud-window` child via Accessibility; only a
  frame that holds still ~1.2 s counts). While one shows, Iris doesn't open on click/hover and draws no wings.
- Open boxes start at top 3 pt; corners follow size: radius = min(34, min(w, h) / 2), so it stays an island all
  the way into the pill. Close = one critically damped spring onto wherever the system pill is now.
- Render the start frame first, then animate (`DispatchQueue.main.async`): doing both in one run-loop turn
  merges them and the box jumps.
- The panel is covered by a `CAMetalLayer`, which makes the whole window take clicks (even alpha 0): the
  panel ignores mouse events outside the box (+6 pt) — re-check this whenever you change panel sizes.
- Displays without a housing get Iris's own floating pill inside the menu bar (I-90).
When you change geometry, measure again (pixel scan / recording), don't reason it out.

## Visual rules (the owner's taste; non-negotiable)

- Flat, solid colour on pure black (OLED). Crisp edges. One accent per category; gold marks state.
- No gradients, no glows, no glass/blur on black, no blob or lava-lamp edges, no metaball goo, no dot
  loaders or orbiting dots. Progress is a solid arc or bar; done is a drawn check; error a short shake.
- Motion by shape and timing only: springs that settle (≤ ~3 % overshoot on size changes), never wobble.
- The open box keeps its drop shadow and hairline; the sidebar is the only glass, and only over the desktop.
- Reduce Motion and Increase Contrast are honoured (`IrisA11y`).

## Testing

- `swift test` (Swift Testing). Tests use temp folders, private pasteboards (`testPasteboard()`), private
  defaults suites, and never open a visible window.
- **Never put test windows on the owner's screen.** No backdrops, no visible probe windows. If a window is
  truly needed: offscreen, transparent, click-through, closed when done. Accessibility checks host views in
  a never-shown window (`accessibilityLabels(_:)`).
- Headless renders: `.build/debug/Iris --snapshot <dir>`, `.build/debug/Iris --ink-frames <dir> [scenarios]`.
- Driving the real app: `.build/iris-ctl <command>` (header of `iris-ctl.swift` lists them). Privileged hooks
  need the per-launch token in `~/Library/Application Support/Iris/control.token`; iris-ctl reads it itself.
  Hooks only act on synthetic inputs named `iris-test-*` (`test-cleanup` removes them).
- **Captures: capture only Iris's own window**: `screencapture -o -l <windowID>` with the id of the 1000-wide
  layer-101 Iris window from `CGWindowListCopyWindowInfo`, never a screen region (that keeps whatever is behind
  the island and whatever the owner has open). Settings and the onboarding card have their own snapshot hooks
  (`settings-snapshot`, `onboarding-snapshot`) that need no Screen Recording.
- Animations: verify by recording (`screencapture -v` at 60 fps of Iris's window, frame montage), not by reasoning.
- The owner may be at the keyboard: don't post synthetic key/mouse events while they're active, never click
  Grant / Import / Reset on their Mac, and never retry a crashing UI in a loop.
- Diagnostics: `~/Library/Logs/iris.log` (events and names only; never clipboard text, file contents or secrets).

## First tasks (in order; details in docs/PLAN.md)

1. Read docs/PLAN.md and docs/DECISIONS.md. Run `swift test` and `./build.sh`.
2. Move the remaining stores onto `IrisPersistence` (Shelf index, clipboard history + pinboards + snippets,
   watched-folder state, tool presets, drafts), no behaviour change, tests for each.
3. `SQLiteStore: IrisPersistence` in `Sources/Iris/Work/`: SQLite C API (no ORM), STRICT tables, WAL on local
   disks, `user_version` migrations, one writer actor; then SQLCipher with a random 256-bit key in the login
   keychain, a recovery key shown once, Settings › Database (create / open / change), `--db` / `IRIS_DB`.
4. Framework-only tools (AVFoundation / ImageIO / CoreImage instead of ffmpeg / magick / exiftool).
5. Use `Capabilities` to gate features by policy; a no-network test; logs scrubbed; Developer ID signing +
   notarization in build.sh (set the real bundle id in Info.plist first).
