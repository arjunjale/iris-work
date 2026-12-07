// iris-ctl <command> [args…] — drives a running Iris (tests, recordings). Work edition.
//   open|close|compose|sidebar|settings|settings-close|probe
//   settings-pane <pane>         Settings on that pane (general shortcuts island drop shelf capture clipboard
//                                automation permissions advanced); settings-search <words…>; settings-state
//   settings-snapshot <new.png>  the Settings window's own pixels to a NEW .png (no Screen Recording needed)
//   island-result|island-pulse|island-wings|island-undo   sample notices / wings for recordings
//   island-page shelf|tools|clipboard   open the island on that page (with the keyboard)
//   island-shelf-select all|none|<n>  select on the Shelf page
//   island-quicklook             Space on the Shelf page: Quick Look the selection (again: close)
//   ql-open <path…> | ql-close   Quick Look on synthetic files (holds Space/Esc/←/→ while up)
//   ql-key space|esc|left|right  run a held key's action; ql-state logs visible/held/index/level to iris.log
//   island-clip-demo on|off      the Clipboard page on synthetic clips (private pasteboard; never the owner's)
//   island-clip-select <n> | island-clip-search <words…> | island-clip-filter <filter>
//   island-clip-act <copy|pin|delete|undoDelete|merge|selectAll|…> (never paste) | island-clip-transform <op>
//   drop <shelf|convert[:<quick convert>]> <iris-test-* path|text>…   a drop through IrisActions
//   test-cleanup                 remove Shelf items / job rows / outcomes named iris-test-*
//   tools-files <path…> | tools-text <text…>   the Tools page with that subject (nothing runs)
//   tools-filter [q] | tools-pick <id> | tools-set <option> <value> | tools-save shelf|next | tools-cancel
//   tools-run                    run the selected tool (only on iris-test-* inputs)
//   ink-open [page] | ink-close  pour the island open WITHOUT the keyboard / fold it back
//   ink-melt [file|link] | ink-eager [kind] | ink-drop <kind> [fail] | ink-done | ink-error | ink-wait | ink-end
//                                the droplet's moods; visuals only, never adds or runs anything
//   ink-mod <command|option|shift|control|none>[,…] [drag kinds…]  pretend modifiers for the droplet's caption
//   ink-instant-drop <path…>     a real drop of iris-test-* files with those modifiers (never Shelf / AirDrop)
//   auto-state                   watched folders → iris.log
//   island-shelf-testonly on|off | island-shelf-add <iris-test path…> [--stack n] | island-stack-…   stacks
//   island-airdrop [path…] | island-airdrop-cancel | island-airdrop-state   (always cancel; never send)
//   island-remember-state | island-remember-age <seconds>
//   island-display-state | island-fake-notchless on|off | island-display-mode … | island-pause … |
//   island-quiet-fake … | island-held-demo | island-pill-menu   displays, quiet modes, pause
//   onboarding-preview [1-4] | onboarding-close | lifecycle-sim … | lifecycle-banner hotkey|none | lifecycle-state
//   capture-… (see Services/Capture/CaptureTestHooks.swift) | ask-… (Services/Tools/ToolsTestHooks.swift)
// Headless: `Iris --ink-frames <dir> [open rest melt splat busy done error wait eager close]`
// renders the ink offscreen to PNGs (no window). `Iris --snapshot <dir>`: every surface to PNG.
//
// Privileged commands (everything that isn't visual only) need the running Iris's per-launch
// token, read here from ~/Library/Application Support/Iris/control.token (0600).
import Foundation
let args = Array(CommandLine.arguments.dropFirst())
let action = args.first ?? "open"
var info: [String: Any] = [:]
if args.count > 1 { info["args"] = Array(args.dropFirst()) }
let tokenURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Iris/control.token")
if let token = try? String(contentsOf: tokenURL, encoding: .utf8) {
    info["token"] = token.trimmingCharacters(in: .whitespacesAndNewlines)
}
DistributedNotificationCenter.default().postNotificationName(
    .init("com.example.iris.work.control"), object: action,
    userInfo: info.isEmpty ? nil : info, deliverImmediately: true)
