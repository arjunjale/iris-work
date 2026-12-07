# The work edition — plan

> Generated from the personal edition's program folder by the exporter (`export-work.sh`).
> Edits here are overwritten on the next sync: put work-edition notes in `docs/work/`.


The plan written for the personal edition (2026-12-07). This repo is its first step: the UI split out with a
JSON persistence seam (`Core/Persistence.swift`). The rest (SQLite/SQLCipher store, Database settings,
framework-only tools, hardening, notarization) is the work queue — CLAUDE.md › First tasks.

Owner, 2026-12-07: "This is going to be the version of the app for my personal laptop. I need another for my
work laptop. That will need to be a standalone binary that can simply use a SQLite DB as the backend. I should
be able to point to a SQLite DB. The DB should be able to be encrypted by my user login. … We will work on this
later."

## 1. What "standalone" means

| | Iris (devMac) | Iris Work |
|---|---|---|
| Backend | the server `/api/iris/*` on the server, the worker worker, Notes sync | **None.** One SQLite file the owner picks |
| Network | CF Access, SSE, uploads | **Zero outbound connections** (enforced, §6) |
| Identity | Firebase / shared keychain group `TEAMID0000.com.example.host` | None. No personal credentials on the machine |
| Bundle / prefs | `com.example.iris.work`, `~/Library/Application Support/Iris` | `com.example.iris.work.work`, its own support folder and defaults domain, so both can't share state by accident |
| Install | `the updater` from `origin/main` | Signed + notarized `.app` in a zip/DMG (§7) |

It is still a `.app` (a menu-bar/overlay GUI on macOS must be a bundle), but self-contained: no helper
services, no daemons, no external binaries required (§5).

## 2. Feature map

| Feature | Work edition | How |
|---|---|---|
| Island, ink, wings, live-activity respect, Quick Look | Same | Shared code |
| Shelf + stacks (references originals, never copies) | Same | Store in SQLite |
| Clipboard history | **Off by default**, opt-in | Store in SQLite, retention + app exclusions (§8) |
| Tools (local) | Same, Apple frameworks only by default | §5 |
| Instant actions / watched folders | Local actions only (convert, Shelf, move, AirDrop) | Upload/share/publish removed |
| AirDrop, Now Playing (Music/Spotify) | Same (if MDM allows) | — |
| Notes quick capture + todos | **Local todos** in the DB, same capture UI + on-device AI parsing | Same parser, a local `TodoStore` |
| Sidebar | Outcomes, local todos, Shelf "saved for later" | No downloads, inbox, media server, server health |
| Downloads, uploads to the server, share links, publish to example.com, the worker convert, media server, server status | **Removed** | Compiled out |

## 3. Architecture

Iris already has the right seam: `Core/IrisBackend.swift` is one protocol with two implementations
(`IrisAPI` live, `DemoBackend` in memory, I-12). Work edition:

1. **Split the package** into `IrisKit` (library: island, sidebar, services, tools — everything not tied to
   the server) and two executables: `Iris` (personal: adds `IrisAPI`, Credentials, HostKit's
   `ServerClient`) and `IrisWork` (adds `IrisStore`/SQLite). A `Capabilities` value decides which pages,
   sidebar sections, drop routes, Settings panes and instant actions exist, so the UI never shows a button
   that can't work. No `#if WORK` scattered through views.
2. **Persistence protocol.** Today each store writes its own JSON (ShelfStore, ClipboardWatcher, OutcomeLog,
   DemoStore todos, Automation rules/seen, tool presets). Introduce `IrisPersistence` with a JSON
   implementation (personal, unchanged behaviour) and a SQLite one (work). Stores talk to the protocol.
   Optional later: move personal to SQLite too, so both editions share one code path.
3. **SQLite layer**: a thin wrapper over the C API (no ORM): prepared statements, `STRICT` tables,
   `PRAGMA foreign_keys=ON`, `journal_mode=WAL` on local disks, `user_version` migrations, one writer actor,
   FTS5 for clipboard and Shelf search.

### Schema (v1)

`meta(key, value)` (schema version, db UUID, created, app version) · `shelf_items` (path, bookmark blob,
title, kind, pinned, added, stack_id) · `stacks` (name, order) · `clips` (kind, text, blob, source_app,
created, pinned) + `clips_fts` · `todos` (title, due, space, done, created) · `outcomes` (kind, title,
detail, created) · `automation_rules`, `automation_seen` · `tool_presets` · `settings(key, value)` (settings
that should travel with the DB; machine-only ones stay in UserDefaults). Image clips over a size cap are not
stored.

## 4. "Point to a DB" and encryption "by my user login"

**Choosing the DB.** Settings › Database: *Create new…*, *Open existing…*, *Show in Finder*, *Change
location* (moves the file, verified), recent DBs. Also `IrisWork --db <path>` and `IRIS_DB=<path>` for
scripting. The path is remembered as a bookmark, so a moved file is found again. One DB open at a time.

**Encryption options:**

| Option | What's encrypted | Unlock | Notes |
|---|---|---|---|
| **A. SQLCipher, key in the login keychain (recommended)** | The whole file (pages, schema, indexes, FTS) | Automatic when you're logged in: the random 256-bit key lives in your login keychain, which your login password unlocks | Vendored SQLCipher amalgamation built against CommonCrypto (BSD-style licence). Optional Touch ID / password gate at launch via `SecAccessControl(.userPresence)` |
| B. Plain SQLite, sensitive columns sealed with CryptoKit AES-GCM, key in keychain | Contents only; table names, row counts, timestamps visible | Same | No vendored C, but leaks metadata and breaks FTS on sealed columns |
| C. Rely on FileVault only | Whole disk, at rest | Login | Baseline on any work Mac, but not per-file: anything that can read your files reads the DB |

Recommendation: **A**, on top of FileVault. Details:
- **Key handling.** The key never touches disk outside the keychain; it is passed to SQLCipher as raw key
  (`PRAGMA key = "x'…'"`) so there's no KDF cost on each open; `cipher_memory_security = ON`.
- **Which keychain.** The data-protection keychain needs an application-identifier entitlement (a
  provisioning profile). A Developer ID build can carry a Developer ID provisioning profile; if that's a
  hassle, the file-based login keychain works without entitlements, with the ACL bound to the app's code
  signature. Decide at build time; both are "unlocked by your login".
- **Recovery.** If the keychain item is lost (new laptop, keychain reset), the DB is unreadable. At creation,
  show a **recovery key** once (and offer to save it to a file of the owner's choice); *Unlock with recovery
  key…* re-imports it. Moving the DB to another Mac = copy file + enter recovery key.
- **Per-DB keys.** Each DB has its own key, keyed in the keychain by the DB's UUID (stored in a tiny
  unencrypted sidecar `<db>.iris` next to it, or derived from the bookmark), so pointing at another DB asks
  for that DB's key/recovery code.
- **Re-key / change protection**: Settings › Database › *Change key*, *Require Touch ID*, *Export decrypted
  copy* (asks first, warns).
- **Network/cloud folders.** WAL is unsafe on network filesystems; iCloud/OneDrive can corrupt a live DB.
  Detect (`URLResourceKey.volumeIsLocalKey`, cloud folders) and warn; use `journal_mode=DELETE` there.

## 5. Tools without the server

Today 48 tools; several shell out to Homebrew binaries: `ffmpeg`/`ffprobe` (video, audio), `magick`
(WebP/AVIF, some image ops), `exiftool` (metadata, file info), `b3sum`. Work laptop may have none of them.

- Prefer Apple frameworks: AVFoundation (`AVAssetExportSession`, `AVAssetReader/Writer`) for compress,
  convert, trim, extract audio, mute, speed, frames, GIF (ImageIO); ImageIO/CoreImage for image convert,
  resize, rotate, metadata strip (`CGImageDestinationCopyImageSource` with removed properties), HEIC;
  PDFKit/Quartz filters for PDF; Vision for OCR/background/QR; Speech (on-device only); FoundationModels;
  Translation; CryptoKit SHA-256 (drop b3 or vendor the BLAKE3 C reference).
- Tools whose external binary is missing are hidden or shown as "needs ffmpeg" — never a broken button.
- Do not bundle ffmpeg/ImageMagick (licensing, size, corporate software policy).
- "Run on the worker" removed.

## 6. Security and privacy (work context)

- **No network**: no `URLSession`, no SSE, no Firebase. A unit test greps the `IrisWork` link map / symbols
  for networking APIs, and `IrisWork` has no `com.apple.security.network.client` entitlement if sandboxed.
  Consider shipping it **sandboxed** (App Sandbox + user-selected file access + bookmarks) — the Shelf's
  bookmarks already fit; watched folders need user-granted folders.
- **Employer policy first.** Clipboard history, Accessibility and Automation on a managed Mac may conflict
  with DLP / acceptable-use policy or be blocked by MDM (PPPC profiles). Check before enabling; the work
  edition defaults to the conservative choice (clipboard history off, no Automation, no screen recording).
- **Clipboard**: skip concealed/transient types (already), exclude password managers and an editable app
  list, retention (e.g. 7 days), "never store images", one-click wipe; FTS index lives inside the encrypted DB.
- **AI**: on-device only (FoundationModels, Speech `requiresOnDeviceRecognition`, Translation with
  downloaded models). No Claude/remote models in the work edition.
- **Logs**: no file content, clip text or paths in logs; `DebugLog`/`AXProbe`/`iris-ctl` hooks compiled out
  of release (same fix as the personal edition's security audit).
- **No personal data on the work laptop**: no GitHub tokens, no Firebase, no keychain group shared with the
  personal apps.

## 7. Build, signing, distribution

- Developer ID Application signing + hardened runtime + **notarization** (`notarytool`), stapled. The
  personal build uses the "Mac Team Provisioning Profile: *" development profile, which only runs on
  registered devices — not appropriate for a work Mac.
- A `make work` / `build-work.sh` producing `IrisWork.app` + zip. Built on the reference Mac (or GitHub Actions on a
  macOS runner), copied over by hand; no `the updater` on the work laptop. Updates: manual at first;
  optional Sparkle later (would need a network exception — keep off).
- Version shown in Settings › About with the DB schema version.

## 8. Work packages (when we start)

1. **Package split + capabilities** (`IrisKit`, `Iris`, `IrisWork`; capability-gated pages/sections/settings;
   personal build unchanged; all tests pass on both).
2. **Persistence protocol + JSON impl** (refactor every store onto it; no behaviour change).
3. **SQLite/SQLCipher store** (wrapper, schema v1, migrations, FTS5, keychain key, recovery key, Touch ID
   gate, network-volume detection; tests with temp DBs incl. wrong key, moved file, migration).
4. **Database settings + first-run** (create/open/change/recovery UI, `--db`, `IRIS_DB`).
5. **Framework-only tools** (AVFoundation/ImageIO replacements; tool availability; tests).
6. **Work hardening** (no-network test, logs, clipboard policy defaults, sandbox decision, signing +
   notarization script, install/uninstall notes).

Rough size: 1 → 2 → (3, 5 in parallel) → 4 → 6; 2–4 working sessions.

## 9. Open questions for the owner

1. Is clipboard history, Accessibility and Automation acceptable on the work Mac under its policy/MDM?
2. Where will the DB live — local disk only, or a synced folder (OneDrive/iCloud)? (Affects journaling and
   safety.)
3. Touch ID on every launch, or unlocked silently with the login keychain?
4. Local todos in the work DB — or should work todos never mix with Notes at all? (Assumed: separate, local.)
5. Sandboxed or not (sandbox = safer, but watched folders/Shelf need explicit folder grants)?


## Security review: work-edition gaps
- **Touch ID needs the data-protection keychain.** `SecAccessControl(.userPresence)` only works on data-protection keychain items. If the build falls back to the file-based login keychain (no provisioning profile), the "Require Touch ID" option is gone. Decide this up front: a Developer ID provisioning profile with `keychain-access-groups` and the data-protection keychain, item `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never synced.
- **Recovery key.** Never offer to save it inside the DB's folder, a synced or cloud folder, or the clipboard (Iris Work's own history would keep it). Show it once for the owner to write down or put in a password manager, and mark it concealed if it's copied (`org.nspasteboard.ConcealedType`).
- **Plaintext outside the DB.** SQLCipher encrypts the main file, WAL and journals. Also set `PRAGMA temp_store = MEMORY`. Thumbnails, clipboard image files over the size cap, Quick Look stand-ins, tool work folders and *Export decrypted copy* all end up in plaintext files: keep them in `$TMPDIR` at 0600, delete them after use, and write exports only to a user-chosen location after a warning.
- **"No network" needs enforcement, not a grep.** Apple frameworks open connections on their own: Translation and FoundationModels asset downloads, Speech, Quick Look and LinkPresentation previews, `NSWorkspace.open(http…)`. A symbol grep won't see them. Only the App Sandbox without `com.apple.security.network.client` enforces it. But sandboxing removes the Accessibility (AX of MenuBarAgent, CGEvent paste) and Automation features the island depends on. So either ship sandboxed with those features off (the conservative work default), or ship unsandboxed and verify with a per-app firewall (LuLu or Little Snitch) during QA, documenting that "no network" is a policy, not a guarantee.
- **No control channel.** In the work edition, compile `iris-ctl`, `TestHooks`, `ControlChannel` and `AXProbe` out with `#if DEBUG`. A token file isn't enough on a machine where endpoint agents run as the user.
- **`--db` / `IRIS_DB`.** Anything that can set the environment can point Iris at another DB. That's fine for same-user, but don't honour `IRIS_DB` from `launchd` plists Iris doesn't own, and show the open DB's path in Settings.
- **Separate everything.** Use a separate bundle id (already planned) *and* a separate keychain access group and App Group, with no `TEAMID0000.com.example.host`, so a work build can never read the personal credential even when signed by the same team.
