import AppKit

/// The `iris-ctl` channel (`com.example.iris.work.control`, TESTING.md): drives a running Iris for
/// tests and screen recordings without touching the mouse. Lives here, not in AppDelegate.
///
/// Any process in the login session can post it, so every command goes through
/// `IrisControl.accept` first: visual-only commands run for anyone; everything else needs
/// this launch's token, which only `iris-ctl` (reading the 0600 token file) attaches.
/// Other observers of the channel (the island's `island-…`/`ink-…`, stacks) must also start
/// with `guard let (command, args) = IrisControl.accept(note) else { return }`.
/// (SECURITY.md S-A1.)
@MainActor
enum ControlChannel {
    struct Handlers {
        var open: () -> Void
        var close: () -> Void
        var sidebar: () -> Void
        var settings: () -> Void
        var settingsClose: () -> Void
        /// One line for ~/Library/Logs/iris-ax.log (`iris-ctl probe`).
        var probe: () -> String
    }

    private static var observer: NSObjectProtocol?

    static func install(_ h: Handlers) {
        guard observer == nil else { return }
        IrisControl.start()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: IrisControl.name, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard let (command, args) = IrisControl.accept(note) else { return }
                if TestHooks.handle(command, args: args) { return }
                switch command {
                case "open", "compose": h.open()
                case "close": h.close()
                case "sidebar": h.sidebar()
                case "settings": h.settings()
                case "settings-close": h.settingsClose()
                case "probe":
                    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/iris-ax.log")
                    DebugLog.append(h.probe(), to: url)
                default: break
                }
            }
        }
    }
}
