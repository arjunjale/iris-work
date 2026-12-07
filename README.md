# Iris (work edition)

Iris is a macOS overlay that lives above every window like an OS feature: an **island** that grows out
of the camera housing at the top of the screen, and a **sidebar** on the right edge. This repo is the
standalone work edition: the island, the Shelf, the Clipboard, Tools, Capture and Ask, with **no
backend, no account and no network**. Everything stays on this Mac.

All rights reserved. The source is public to read; it is not licensed for reuse or redistribution.

## Build, run, test

Requirements: macOS 26 (Tahoe) or later, Xcode 26 command-line tools (Swift 6.2). No dependencies.

```sh
swift build                 # debug build
swift test                  # the unit tests (Swift Testing; never put a window on screen)
./build.sh                  # .build/Iris.app, ad-hoc signed, + .build/iris-ctl
./build.sh --install        # also copy to /Applications and launch it
./build.sh --sign "Developer ID Application: …"   # a real identity instead of ad hoc
```

Ad-hoc builds run on the Mac that built them. macOS asks for Accessibility / Screen Recording again after
each rebuild because the signature changes. Developer ID signing and notarization are the next step
(docs/PLAN.md §7).

Headless checks, no windows: `.build/debug/Iris --snapshot <dir>` renders every surface to PNG;
`.build/debug/Iris --ink-frames <dir>` renders the island's ink shapes.

Iris asks for, and only works fully with:
- **Accessibility**: to see macOS's own live-activity pill (so Iris gets out of its way) and for ⌘↩ paste
  from the Clipboard page.
- **Screen Recording**: only for Capture (area / window / screen / scrolling).
- **Speech recognition**: only for Tools › Transcribe (on-device).
Check your employer's device policy (MDM / PPPC) before granting these. Clipboard history is **off** until
you turn it on in Settings › Clipboard.

## Layout

```
Package.swift            one executable target (Iris) + tests (IrisTests); no dependencies
build.sh                 builds and signs Iris.app; Info.plist, Iris.entitlements
iris-ctl.swift           drives a running Iris for tests (`.build/iris-ctl <command>`)
Sources/Iris/App         AppDelegate, hot keys, overlay panels, hot edges, Settings, lifecycle, onboarding
Sources/Iris/Core        IrisCore (settings, capabilities), Persistence.swift (the storage seam), JSON, hashing
Sources/Iris/Services     Shelf, clipboard (history, paste stack, pinboards, snippets), Tools engine and tools,
                         instant actions, watched folders, Capture, Ask (on-device planner), Undo
Sources/Iris/Island      the island: geometry, Metal ink, wings, pages, tab bar, notices, Quick Look, pill menu
Sources/Iris/Sidebar     the right-edge sidebar (Outcomes, Recent copies)
Tests/IrisTests          unit tests
docs/                    DECISIONS, BUGS, RESEARCH (measurements), PLAN (where this edition is going)
```

## Where work-only code goes (important)

Most files here are **exported** from the personal edition by a script (`export-work.sh`, which lives
with the personal edition, not here). A sync replaces exactly the files listed in `.export-manifest` and
deletes the ones that left the export. It never touches anything else.

Put work-only code and docs **outside the manifest**:
- `Sources/Iris/Work/` for app code (the target picks it up automatically),
- `Tests/IrisTests/Work/` for tests,
- `docs/work/` for notes.

To change an exported file, prefer a small hook into `Work/` code. If you must edit an exported file, keep
the edit small: syncs land on an `upstream` branch and are merged into `main` (below), so git merges your
edit with the new version.

Sync workflow (the owner runs the exporter on a machine that has the personal edition):
1. `git switch upstream` in this repo (create it once from the initial commit: `git branch upstream <first commit>`).
2. Run the exporter into this checkout, commit "Sync from upstream".
3. `git switch main && git merge upstream`, resolve, `swift test`.

## What's intentionally missing

The personal edition talks to a home server. None of that is here:
- the backend client, credentials and sign-in, the event stream, uploads, downloads, share links and
  publishing, remote conversions, server status, alerts and approvals, the inbox;
- the Download and Drop pages, the Now Playing page and wings;
- todos / quick capture synced to a notes app (the capture UI and its date parser are a good candidate to
  bring back over a local `TodoStore`: docs/PLAN.md §2);
- the keychain access group, App Group and provisioning-profile signing.

Instant actions, watched folders, the Tools page and Capture only offer local actions: the Shelf,
conversions with the built-in tools (results next to the original, never over it), Move to folder,
AirDrop, copy / save / markup / text / QR.

## Storage

`~/Library/Application Support/Iris/` (Shelf index, clipboard history, outcomes, drafts; 0600 files) and the
`com.example.iris.work` defaults domain. Outcomes already go through `IrisPersistence`
(`Core/Persistence.swift`); the other stores move to it next, then to the encrypted SQLite store
(docs/PLAN.md §3–§4).
