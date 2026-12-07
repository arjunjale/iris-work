import AppKit
import Foundation

/// How a spec run went: the droplet shows `caption` under a check or an exclamation;
/// automation records it per rule.
struct ActionRunResult: Hashable, Sendable {
    var ok: Bool
    var caption: String
    var detail: String?
    /// Files the action made (tool outputs) or where it put things (moves).
    var outputs: [URL] = []
    /// Already in the Outcomes log (IrisActions / TransferQueue log their own).
    var logged = false
}

/// Runs an `IrisActionSpec` on a drop / a file. The Shelf goes through IrisActions
/// without announcing (no result capsule: I-28); conversions through the Tools engine
/// with outputs next to the originals (I-34). Never opens Iris.
@MainActor
final class ActionRunner {
    static let shared = ActionRunner()

    var actions: () -> IrisActions? = { IrisServices.shared.actions }
    var engine: () -> ToolEngine = { ToolEngine.shared }
    var outcomes: () -> OutcomeLog? = { IrisServices.shared.outcomes }
    var prefs: () -> ActionPrefs = { ActionPrefs.shared }
    /// AirDrop: the system picker for these files (false: AirDrop can't take them).
    var airdrop: ([URL]) -> Bool = { urls in
        guard let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: urls) else { return false }
        s.perform(withItems: urls)
        return true
    }

    /// - Parameter label: prefixed to the Outcomes title (a rule's name).
    func run(_ spec: IrisActionSpec, on payload: DropPayload, label: String? = nil) async -> ActionRunResult {
        var r: ActionRunResult
        switch spec.kind {
        case .none:
            r = ActionRunResult(ok: false, caption: "No action")
        case .shelf:
            r = await viaActions(spec, payload)
        case .convert:
            r = await convert(payload, toShelf: spec.resultsToShelf == true)
        case .tool:
            r = await tool(spec, payload)
        case .move:
            r = move(payload, to: spec.folder)
        case .airdrop:
            let files = payload.fileURLs
            r = files.isEmpty ? ActionRunResult(ok: false, caption: "AirDrop takes files")
                : airdrop(files) ? ActionRunResult(ok: true, caption: "AirDrop · pick a device")
                : ActionRunResult(ok: false, caption: "AirDrop can't send that")
        }
        if !r.logged, spec.kind != .none, spec.kind != .airdrop, !(spec.kind == .shelf && label == nil) {
            record(r, spec: spec, label: label)
        }
        DebugLog.write("actions: \(spec.kind.rawValue)\(label.map { " [\($0)]" } ?? "") → ok=\(r.ok) \(r.caption)")
        return r
    }

    // MARK: Kinds

    private func viaActions(_ spec: IrisActionSpec, _ payload: DropPayload) async -> ActionRunResult {
        guard let actions = actions(), let target = spec.dropTarget else {
            return ActionRunResult(ok: false, caption: "Iris isn't ready yet")
        }
        let res = await actions.perform(payload, on: target, announce: false)
        // IrisActions logs failures. A successful Shelf add isn't logged.
        return ActionRunResult(ok: !res.failed, caption: res.failed ? (res.detail ?? res.title) : res.title,
                               detail: res.detail, logged: !(spec.kind == .shelf && !res.failed))
    }

    /// The kind's default conversion (ActionPrefs › convert defaults), per kind of file.
    private func convert(_ payload: DropPayload, toShelf: Bool) async -> ActionRunResult {
        let subject = ToolSubjectInfo(files: payload.fileURLs)
        let prefs = prefs()
        var groups: [(ToolPreset, [URL])] = []
        for (url, kind) in zip(subject.files, subject.kinds) {
            guard let p = prefs.convertPreset(for: kind) else { continue }
            if let i = groups.firstIndex(where: { $0.0 == p }) { groups[i].1.append(url) } else { groups.append((p, [url])) }
        }
        guard !groups.isEmpty else { return ActionRunResult(ok: false, caption: "Nothing to convert in that") }
        var results: [ActionRunResult] = []
        for (preset, files) in groups {
            results.append(await runTool(preset, files: files, toShelf: toShelf))
        }
        if results.count == 1 { return results[0] }
        let ok = results.allSatisfy(\.ok)
        let made = results.flatMap(\.outputs)
        return ActionRunResult(ok: ok, caption: ok ? "\(made.count) files made" : (results.first { !$0.ok }?.caption ?? "Some didn't work"),
                               detail: results.compactMap(\.detail).joined(separator: " · ").nilIfEmpty, outputs: made)
    }

    private func tool(_ spec: IrisActionSpec, _ payload: DropPayload) async -> ActionRunResult {
        guard let preset = spec.tool else { return ActionRunResult(ok: false, caption: "No tool chosen") }
        return await runTool(preset, files: payload.fileURLs, text: payload.text, toShelf: spec.resultsToShelf == true)
    }

    func runTool(_ preset: ToolPreset, files: [URL], text: String? = nil, toShelf: Bool) async -> ActionRunResult {
        guard let tool = preset.tool else {
            return ActionRunResult(ok: false, caption: "Unknown tool \(preset.toolId)")
        }
        let subject = ToolSubjectInfo(files: files, text: text)
        guard tool.accepts.applies(to: subject) else {
            return ActionRunResult(ok: false, caption: "\(tool.title) can't use that")
        }
        let engine = engine()
        let values = preset.resolvedValues(for: tool)
        let job = engine.run(tool, on: subject, values: values, remember: false, toShelf: toShelf)
        await job.task?.value
        let outputs = job.outputs.map(\.url)
        switch job.state {
        case .done:
            let what = outputs.count == 1 ? outputs[0].lastPathComponent : outputs.isEmpty ? "Done" : "\(outputs.count) files"
            let caption = job.failures.isEmpty ? (job.note.map { "\(tool.title) · \($0)" } ?? "\(tool.title) · \(what)")
                                               : "\(job.failures.count) of \(files.count) didn't work"
            // A job that ran > 2 s had a Transfers row, which logged "Converted …" already.
            // Outcomes detail: which file became which ("a.png → a (compressed).jpg").
            let input = files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
            let detail = outputs.isEmpty ? input : "\(input) → \(what)"
            return ActionRunResult(ok: job.failures.isEmpty, caption: caption, detail: detail, outputs: outputs,
                                   logged: job.rowId != nil)
        case .cancelled:
            return ActionRunResult(ok: false, caption: "Cancelled")
        default:
            return ActionRunResult(ok: false, caption: job.error ?? "\(tool.title) failed", detail: job.error,
                                   logged: job.rowId != nil)
        }
    }

    /// Into `folder` under a free name (never replaces anything); refused across disks
    /// is fine here (a plain move), but never into the file's own folder.
    private func move(_ payload: DropPayload, to folder: String?) -> ActionRunResult {
        guard let folder, !folder.isEmpty else { return ActionRunResult(ok: false, caption: "No folder to move to") }
        let dest = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dest.path, isDirectory: &isDir), isDir.boolValue else {
            return ActionRunResult(ok: false, caption: "\(dest.lastPathComponent) isn't a folder")
        }
        var moved: [URL] = []
        var failed: String?
        for f in payload.fileURLs {
            if f.deletingLastPathComponent().standardizedFileURL.path == dest.standardizedFileURL.path { continue }
            let to = ToolNames.free(f.lastPathComponent, in: dest)
            do { try fm.moveItem(at: f, to: to); moved.append(to) } catch { failed = ToolEngine.plain(error) }
        }
        if let failed, moved.isEmpty { return ActionRunResult(ok: false, caption: failed) }
        let what = moved.count == 1 ? moved[0].lastPathComponent : "\(moved.count) files"
        return ActionRunResult(ok: failed == nil, caption: "Moved \(what) to \(dest.lastPathComponent)", detail: failed, outputs: moved)
    }

    // MARK: Outcomes

    private func record(_ r: ActionRunResult, spec: IrisActionSpec, label: String?) {
        guard let log = outcomes() else { return }
        let kind: Outcome.Kind = switch spec.kind {
        case .convert, .tool: .convert
        default: .other
        }
        let title = label.map { "\($0): \(r.caption)" } ?? r.caption
        log.record(Outcome(id: UUID(), key: "action-\(UUID().uuidString)", kind: kind, state: r.ok ? .done : .failed,
                           title: title, detail: r.detail, path: r.outputs.first?.path, link: nil, transferId: nil, at: .now))
    }
}
