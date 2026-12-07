# Iris — bugs and their fixes (work edition)

> Generated from the personal edition's program folder by the exporter (`export-work.sh`).
> Edits here are overwritten on the next sync: put work-edition notes in `docs/work/`.


UI bugs (geometry, animation, clicks, Quick Look, drops, Shelf, Settings, Clipboard, Capture, Tools) and how
they were fixed, from the personal edition's log. Rows about features this edition doesn't have are left out.

## Island position, sizing and geometry
- **B-1 — The island drew as a notch hanging off the top.** It was designed as a notch extension. Rebuilt as a floating island, rounded on every corner, opening down and wide (I-4). Fixed.
- **B-2 — The island sat under the menu bar; menu-bar icons drew over it.** `NSPanel.isFloatingPanel = true` resets `level` to `.floating`. Set `isFloatingPanel` before `level` (island `.popUpMenu`). Fixed.
- **B-3 — The island stuck out of the top of the screen and didn't line up with the pill.** The safe-area band (70 × 47.5 pt) is not the visible pill. Geometry is measured, not derived: resting pill top 9.5 / height 37.5, hover pill top 6.5 / height 43.5 (I-5, RESEARCH). Fixed.
- **B-4 — Wings' hover shape was 7/43 pt against macOS's 6.5–50 pt, and hover was sampled only every 0.2 s.** Matched exactly; follows every pointer move (polish report #1). Fixed.
- **B-5 — With a live activity showing, Iris's pill was thinner/shorter than macOS's pill (5–10 px), and minimised into something smaller than the pill.** Iris rested on the bare pill, not the live-activity pill. Wings now rest on the live-activity pill read from Accessibility (`SystemIsland.steadyLiveRect`), fitted by eye to top 8.5 / height 40, adjustable in Settings › Island fit (I-19). Owner asked to move to the real ActivityKit API when macOS 27.3 is public (I-20, TODO). Fixed; long-term fix pending.
- **B-6 — Live activity: Iris opened after ~2 s on its own / acted strangely.** The live-activity rect flickered during macOS's own animations. Only a rect that holds steady for ~1.2 s counts ("steady" filter). Fixed.
- **B-7 — Island opened too narrow.** Owner wanted it much wider. Widened; later widened again for the Shelf (I-16, I-27). Fixed.
- **B-8 — External displays / clamshell: an invisible 120 × 32 click catcher sat in the external menu bar (eating clicks on long app menus) and drops only worked on the built-in display; geometry measured on the reference Mac only.** `NSScreen.islandScreen` = built-in else main, with a made-up fallback rect. Fixed (I-90, I-91, `iris-displays`): notchless displays get Iris's own drawn pill (the catcher sits exactly on something visible), no catcher at all where the island is off, the droplet follows the drag's display. Floating pill verified on the reference Mac with the debug override; a real external monitor and other scaling modes still need the owner. **Watch.**

## Opening, closing and clicks
- **B-9 — Hover opened Iris when the owner wanted click only; then the reverse.** Preference changed twice; final: opens when the pointer reaches the strip between the pill and the bezel (top edge), or a click on the pill, or ⌥Space; never while a live activity shows (I-7, I-8). Fixed.
- **B-10 — Clicking the pill did nothing.** macOS's island takes clicks above any window level, including `.screenSaver`. A global mouse monitor plus a hit panel over the pill handle them. Fixed.
- **B-11 — Pushing the pointer *through* the island to the top didn't open it.** The pointer pushed to the top reports `y == screen.maxY`, which `NSRect.contains` excludes. Fixed.
- **B-12 — Closing by clicking the pill animated differently from closing by clicking outside (folded into the centre of the pill, not its top).** When the pointer is on the pill, macOS shows the bigger *hover* pill; Iris was folding into the resting pill. The pill hover rect now covers the whole menu-bar band and the close folds into the hover pill. Fixed (owner: "You are 100% correct").
- **B-13 — Close-to-top attempt made it worse.** I moved the close target higher; owner: "No it was better before." Reverted. Fixed.
- **B-14 — Opening started at the resting pill, so it looked too small at first.** I changed opening to start from the resting pill. Wrong: the cursor is in the menu bar, so macOS shows the hover pill. Reverted to start from the hover pill. Fixed.
- **B-15 — Opening grew wide first, tall later; then it grew from the centre of the pill instead of from the top.** The ink renderer has its own physics, so SwiftUI timing tweaks did nothing, and `InkPhysics` sprang the box *centre*. Now springs the top edge (`top` spring, `cy = top + h/2`), height response 0.26 (fast), width 0.4. Verified by recording: top edge stays at 7–14 px. Fixed.
- **B-16 — The open morph collapsed into a jump to full size.** Start and end state set in the same run-loop turn merge. Draw the start frame first, animate on the next pass. Fixed.
- **B-17 — Opening felt slightly slow.** Springs tightened (width 0.36 delay 0.05, height 0.22). Fixed.
- **B-18 — Sometimes clicking outside Iris doesn't close it.** Reported 2026-12-07. Cause: the island's panel is much bigger than the box (1000 × 470+ pt) and covered by the ink's `CAMetalLayer`, which makes the whole window hit-testable (transparent pixels included). A click beside/below the box or on the menu bar band it covers was a click in Iris's own window: no global monitor saw it, the panel stayed key, and the click never reached the app underneath. Fix (I-41, `iris-stacks`): the panel takes the pointer only over the box (+6 pt) and passes it through elsewhere; a local monitor closes the island if a click still lands on the panel outside the box; every decision logged. Verified with real clicks into a probe window. **Watch** (owner pointer pass).

## Animation and look
- **B-19 — Open/close animation didn't feel like a spring/genie into the pill.** Rebuilt as one-motion close, corners following size (I-9), then as one ink body (I-21). Fixed.
- **B-20 — A gray rectangle appeared on the owner's screen.** The ink agent's recording backdrop window. Removed; agents may never leave visible debug windows. Fixed.
- **B-21 — "Lava lamp": blobby, wobbling, metaball edges; then deep "splat" edges that also looked wrong.** Rejected looks (I-23). Clean continuous-corner box; motion by shape and timing (I-24). Fixed.
- **B-22 — Three-ball / orbiting-dot loader looked awful.** Replaced by flat glyphs and a crisp check (I-24). Fixed.
- **B-23 — Gradients, glows, glass on OLED black.** Removed from the island; gold glow on selected Shelf tiles and blur behind the empty Shelf removed in UI 3. Sidebar keeps Liquid Glass over the desktop (I-15). Fixed.
- **B-25 — Clipboard page opened at 75–95 fps against 120 fps for other pages.** Live search field during the opening spring. Look-alike field until it settles, list built after 280 ms, memoized analysis → 105–111 fps. Remaining gap is in TODO. Watch.

## Drag and drop, Shelf
- **B-26 — Every file added to the Shelf was copied.** Owner: never copy. The Shelf now references originals (path + bookmark), follows moves, shows "Missing" when gone; old copies migrated back and moved to the Trash (I-26). Fixed.
- **B-27 — The same file could be added to the Shelf many times.** Duplicate-proof by real path (`pathKey`), re-adding bumps the existing item (I-29). Fixed.
- **B-29 — A big "Added to Shelf" result appeared after a drop instead of the droplet's own feedback; it also lasted too long.** Success is a 300×46 capsule for 2 s (I-27); droplet drops show no capsule at all, only the droplet's done state (`showResult` guard). Fixed.
- **B-30 — Real drags from Finder/Photos/Mail, multi-item drag out, modifier drops: tested only with simulated drops.** Owner pointer pass in TODO. Watch.

## Quick Look
- **B-31 — The second Space didn't close Quick Look; it opened Finder's (or the app underneath's) Quick Look instead.** Iris is a non-activating accessory app, so its panel is never key: Space went to the frontmost app. While Quick Look is up Iris holds Space/Esc/←/→ as Carbon hot keys and releases them on close; a click elsewhere or another app activating also closes it (I-30). Fixed; one unexplained miss after switching to Chrome. Watch.
- **B-32 — Quick Look opened behind the island.** Quick Look resets its level when it orders in. Level = island + 1, set again after it appears. Fixed.

## Engineering and test
- **B-40 — Tests leaked 66 preference plists.** Tests clean up; the leaked files were moved to scratch. Fixed.
- **B-42 — First `ffmpeg` frame extraction from a recording sometimes produced no frames.** Rerun with explicit paths. Fixed (process note).
- **B-43 — Region screenshots captured private content behind the island.** Deleted unviewed; agents now capture only Iris's own windows (`screencapture -l <windowID>`). Fixed (process rule).
- **B-45 — Debug scaffolding (`DebugLog`, `AXProbe`, `iris-ctl` control hook) ships in release.** Any local process could drive Iris through `com.example.iris.work.control`. Branch `iris-security` (5cee4f6): the observer moved to `App/ControlChannel.swift`; privileged commands need the per-launch token `iris-ctl` reads (SECURITY.md S-A1); `DebugLog` is 0600, rotates at 5 MB, never logs hook args, and tests log to `$TMPDIR`; `AXProbe` stays unreferenced (Permissions pane will replace it). Island/stacks observers still need the one-line `IrisControl.accept` change (SECURITY.md hand-off). Fixed in branch (App side); Open (Island side).

## Stacks, AirDrop, remember, Now Playing
- **B-47 — The AirDrop picker takes key, which closed the island under it ("lost key focus").** The resign-key close now skips while `AirDrop.isPresenting`. Fixed.
- **B-48 — Closing the AirDrop picker's windows sends no delegate callback, so Iris could wait forever.** A 0.5 s watchdog ends the session when the `SHK…` windows are gone. Fixed.
- **B-49 — The instant action ⌃ (AirDrop) opened the picker with no source window or level.** `ActionRunner.airdrop` now goes through the island's presenter (anchored, level 102). Fixed (needs a real ⌃-drop to confirm: Watch).
- **B-50 — After the AirDrop picker closed, an island opened without the keyboard took it.** The keyboard goes back only if the island had it. Fixed.
- **B-51 — Shell heredoc inside a `&&` chain hung an agent command (no stdin).** Process note: write helper files in their own step. Fixed (process).

## Settings
- **B-80 — Hot keys failed silently when another app held them.** `HotKeys.register` only NSLogged. HotKeyCenter records the status; Settings › Shortcuts shows "Taken" and the pane gets a red dot; the recorder refuses taken keys (I-72). Fixed.
- **B-81 — Text fields in Settings couldn't paste, copy or select all.** Iris is an accessory app with no main menu, so ⌘V never reached the field. `SettingsPanel.performKeyEquivalent` sends cut/copy/paste/selectAll/undo down the responder chain (⌘W closes, ⌘F searches). Fixed.
- **B-83 — The Settings window came up 684×505 instead of 760×560.** NSHostingView sized the window to SwiftUI's ideal size. `sizingOptions = []`. Fixed.
- **B-84 — `screencapture -l <id>` says "could not create image from window" from the agent's terminal.** That terminal has no Screen Recording grant this session. `iris-ctl settings-snapshot <new.png>` writes the window's own pixels (`cacheDisplay`): no grant, only Iris's window, never over an existing file. Workaround.
- **B-85 — Reloading prefs after a reset wrote every default back as an explicit value.** Each property's didSet saved. `reload()` sets a `loading` flag that skips the writes (IrisSettings, ActionPrefs, IslandPrefs). Fixed (test `reloadDoesNotWriteBack`).

## Polish 2: undo, keyboard, accessibility, one vocabulary
- **B-110 — Finder's "Convert…" in the sidebar did nothing.** It fetched the selection and waited for an ops menu no view drew. It opens the island's Tools page with the selection now (I-100). Fixed.
- **B-114 — ←/→ always switched pages, even on the Shelf grid; no keyboard selection on the grids.** Arrows move through Shelf/Tools/Drop grids now; ⌃Tab switches pages (I-103). Fixed.
- **B-115 — VoiceOver read the island as unlabelled images.** Two labels existed in the whole UI and nothing was announced. Labels on every tile/row/tab/button and the droplet; notices, results and undo announced (I-104). Fixed.
- **B-116 — Reduce Motion was ignored outside the ink** (page springs, content arrival, sidebar slide). Fixed (I-104).
- **B-118 — The Drop page's Convert grid left a gap above a short last row.** The empty cells' `Color.clear` fillers had no height, so the short row stretched and its tiles floated down (seen in the snapshot with 8 quick converts). Fillers are tile-height now. Fixed.
- **B-119 — A button inside the empty Shelf got no clicks.** The Shelf's AppKit drop/selection layer covers the empty state and swallows them. The "Paste from the clipboard" button sits below that layer. Fixed (process note: nothing clickable under `ShelfGridInteraction`).

## Displays, quiet modes, pill menu
- **B-100 — The pill menu opened scrolled (its first item hidden behind a scroll arrow).** It was positioned with a point converted into the catcher's view; AppKit placed it as if above the screen. Now anchored in screen coordinates (`popUp(…, in: nil)`), clamped under the menu bar. Fixed.
- **B-101 — Paused wings were as wide as a transfer's for one tiny pause mark.** Wings were a fixed 68 pt each side. Paused wings are 30 pt (`Wings.width`). Fixed.
- **B-105 — Focus can't be read.** No API without the Communication Notifications entitlement; the DoNotDisturb store is TCC-protected; macOS 26 doesn't expose Control Center's menu extras through AX (`AXExtrasMenuBar` has no value; only third-party extras are listed). The quiet-in-Focus switch has no effect. Open (platform).

## Clipboard 2
- **B-130 — The cap steppers deleted clip history for good** (bug hunt #21, clipboard half). Settings wrote on every stepper step and `LivePrefs.changed` trimmed at once: stepping Keep 200 → 10 → 200 deleted 190 clips and their files. The clipboard caps (Keep, Forget after, size, on/off) now apply once the value has stopped changing for 1 s (`ClipTrimDebounce`), and trimming never touches pinned clips. Fixed (test `capsApplyOnlyOnceTheStepperSettles`). The Shelf half is another team's.
- **B-131 — Image clips never de-duplicated, and history was bounded only by count** (bug hunt #22). Each copy wrote a fresh `UUID.png`, so the same screenshot copied twice was two clips and two files; 200 × up to 40 MB. Image files are now named by their SHA-256 (the same picture is one file and one clip, moved to the top), a file is deleted only when no clip (or pending undo) still uses it, a byte cap joins the count cap (`clipboard.maxMB`, 500 MB; oldest unpinned first), and files no clip refers to are removed at start. Fixed (tests `sameImageIsOneClipAndOneFile`, `byteCapDropsOldestUnpinnedFirst`).
- **B-132 — The Clipboard page still opened with late frames** (B-25, TODO). Measured on the base build: 106–114 fps, 4–5 late, worst 33–67 ms per open. The ScrollView/LazyVStack list is now a manual list (I-127) built at once, and the detail, the real search field, the Pause menu (a SwiftUI `Menu` + `TimelineView`) and the pinboard chips' context menus are built after the box settles — each was measured to cost frames mid-spring. Result in the report. Fixed.
- **B-133 — "Open" on a clip opened any URL scheme** (S-A17). Only http, https and mailto now. Fixed.

## Ask, local OCR, more tools
- **B-140 — Renaming Shelf tool outputs orphaned them** (bug hunt #5). The rename moved `files/<id>/out.txt` inside Iris's folder; owned items have no bookmark, so the item went missing and was dropped at the next launch, leaving the file outside the caps. The items follow the rename now (and its Undo); New folder refuses Iris's copies (I-135). Fixed (`AskBugFixTests`).
- **B-142 — Undo of "New folder (Copy in)" trashed the whole folder**, including files added to it since (bug hunt #28). Only Iris's copies go; the folder only when empty. Fixed.
- **B-143 — A cancel that arrived before `process.run()` was lost** (bug hunt #29): ffmpeg kept encoding. `CancelLatch` in `ProcessRunner`: whichever of launch / cancel comes second terminates. Fixed.
- **B-145 — Result rows showed the generic file icon.** Quick Look thumbnails (I-137). Fixed.
- **B-146 — Esc with an Ask plan up would close the whole island.** One line in the island's Esc handling asks `ToolsUI.escape()` first: cancel a running job / leave the confirm / clear Ask, then close. Fixed.
- **B-147 — The keyword planner picked "Compress video" for "turn this video into a gif".** Words that name the file kind ("video", "pdf", "photos") weighed like verbs. They count 1 now. Fixed (`AskKeywordTests`).
- **B-148 — Apple Intelligence planned "Compress (zip)" for "combine these into one pdf and compress it".** Seen on the reference Mac in the first live run: the tool's title says "Compress". Zip is only offered to the planners when the words say zip/archive, and the instructions say which Compress means smaller. The live test now expects merge → Compress PDF. Fixed.
- **B-149 — Apple Intelligence added steps nobody asked for** ("combine these into one pdf" → merge, then compress), even with "only add a step the request asks for" in the instructions. Run plans from the model keep a step after the first only when the request's words point at it (`trimUnrequested`), and the panel says what was left out. Fixed (`addsNoStepsNobodyAskedFor`, live).

## Capture
- **B-120 — Pixelate let the original show through its edge blocks.** The first version drew the region into a block grid sized up to whole blocks, so the last row/column averaged picture with transparency and came out partly see-through over the original. Now the whole region is squeezed into `ceil(w/b) × ceil(h/b)` pixels and drawn back nearest-neighbour: every block opaque (`pixelateIsTrueBlocksFromTheOriginal`). Fixed.
- **B-121 — Scrolling capture didn't scroll a window the pointer wasn't over.** Pixel scroll events posted to the owning app (`postToPid` with the window fields set) were ignored by AppKit; through the HID tap they scroll whatever is under the pointer. Iris now scrolls through Accessibility (the scroll area's scroll bar `AXValue`) and only falls back to HID events at the pointer, moving the pointer into the area in the real flow (I-113). Verified on a synthetic 160-line window: 20 frames, 6 850 px, every line once, in order. Fixed.
- **B-122 — The Accessibility scroller gave up on scroll areas whose document isn't accessible** (a plain `NSView` document reports no size, so the step couldn't be computed). It starts at 4 % of the bar per step and corrects each step from the movement the stitcher measured. Fixed.
- **B-123 — Text and QR on the card took ~10 s the first time in the app** (the first Vision request in the process loads its models; later ones ~45 ms) and a failure was only visible as a card line that the next action overwrote. Failures are logged now (`capture: text failed`); the busy line ("Reading text…") stays while it works. **Watch** (consider prewarming Vision at the first capture).
- **B-124 — The card's actions were cut off ("tartar…") and it had 28 pt of empty black at the bottom.** 38 pt buttons were too narrow; the height assumed a taller layout. Buttons 44 pt, card 680 × 128. Fixed.
- **B-125 — A tall scrolling capture showed as a sliver in the card's thumbnail.** Fit-to-box made an 870 × 6 850 image 13 pt wide. Images more than twice as tall as wide show their top at full width. Fixed.
- **B-126 — Scroll captures that end exactly at a window's bottom edge carry its rounded corner** (a few wallpaper pixels at the left/right end of each stitched strip). The strip is the area's bottom rows, and the window's corner is in them. Select inside the content. **Open** (could ignore the outer 8 px corners of the band).
