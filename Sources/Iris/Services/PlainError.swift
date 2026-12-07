import Foundation

/// Every error Iris shows is plain words with a next step (I-105): no URLError codes, no
/// "The operation couldn't be completed", no exit statuses. The raw error goes to the log.
enum PlainError {
    static func describe(_ error: Error) -> String {
        let text = message(for: error)
        DebugLog.write("error shown: \(text) ← \(String(describing: error).prefix(300))")
        return text
    }

    /// Pure: tested.
    static func message(for error: Error) -> String {
        if error is CancellationError { return "Cancelled." }
        if let u = error as? URLError { return network(u.code) }
        if let f = error as? ProcessRunner.Failure {
            let tail = f.stderr.split(whereSeparator: \.isNewline).last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            let why = tail.isEmpty || tail.count > 140 ? "" : " (\(tail))"
            return "\(f.tool) couldn't finish\(why). Check the file opens, then try again."
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return "Iris isn't allowed to use that folder. Allow it in System Settings › Privacy & Security › Files and Folders."
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                return "That file isn't there anymore. It may have been moved or deleted."
            case NSFileWriteOutOfSpaceError:
                return "This Mac is out of space. Free some up, then try again."
            case NSFileWriteFileExistsError:
                return "Something with that name is already there. Nothing was replaced."
            default: break
            }
        }
        if ns.domain == NSURLErrorDomain { return network(URLError.Code(rawValue: ns.code)) }
        if let l = error as? LocalizedError, let d = l.errorDescription, !d.isEmpty { return sentence(d) }
        let d = error.localizedDescription
        if d.contains("couldn’t be completed") || d.contains("couldn't be completed") || d.isEmpty {
            return "That didn't work. Try again; if it keeps failing, the details are in Iris's log."
        }
        return sentence(d)
    }

    /// Iris Work makes no network calls itself; a URL error can only come from a system
    /// framework (a model or language download, say).
    static func network(_ code: URLError.Code) -> String {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return "You're offline. Try again when you're back online."
        case .cancelled:
            return "Cancelled."
        default:
            return "A download macOS needed didn't finish. Try again in a moment."
        }
    }

    /// Capitalised, ends with a full stop.
    private static func sentence(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "That didn't work. Try again." }
        t = t.prefix(1).uppercased() + t.dropFirst()
        if let last = t.last, !".!?".contains(last) { t += "." }
        return t
    }
}
