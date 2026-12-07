import AppKit
import Foundation
import Observation

/// Every tool the Tools page offers, in display order (DECISIONS I-34).
enum ToolRegistry {
    static let all: [IrisTool] = ImageTools.all + MediaTools.video + MediaTools.audio + PDFTools.all
        + TextTools.all + FileTools.all

    static func tool(_ id: String) -> IrisTool? { all.first { $0.id == id } }
}

/// One output on the page: where it is, and whether it's on the Shelf.
struct ToolOutput: Identifiable, Hashable, Sendable {
    var id: String { url.path }
    var url: URL
    /// In Iris's own folder (the Shelf owns it) rather than next to the original.
    var inIrisFolder: Bool
    var shelfItemId: UUID?
}

/// One run of a tool (the page lists the latest).
@MainActor @Observable
final class ToolJob: Identifiable {
    enum State: Equatable { case running, done, failed, cancelled }

    let id = UUID()
    let toolId: String
    let title: String
    let startedAt = Date.now
    var state: State = .running
    var progress: Double = 0
    var detail = ""
    var outputs: [ToolOutput] = []
    var text: String?
    var swatches: [String] = []
    var references: [URL] = []
    var note: String?
    var error: String?
    /// Per-file failures in a batch that otherwise worked.
    var failures: [String] = []
    var moves: [ToolMove] = []
    var createdFolders: [URL] = []
    var copies: [URL] = []
    var undone = false
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var rowId: String?
    /// The files it worked on (Save as text goes next to the first).
    @ObservationIgnored var inputs: [URL] = []

    init(toolId: String, title: String) {
        self.toolId = toolId
        self.title = title
    }

    var canUndo: Bool { state == .done && !undone && (!moves.isEmpty || !createdFolders.isEmpty) }
}

/// Runs tools: resolves inputs, runs them on this Mac, places outputs (next to the
/// original by default, never over anything; Iris's folder + the Shelf otherwise),
/// cleans its temp folders, remembers options, and mirrors long jobs in Transfers.
@MainActor @Observable
final class ToolEngine {
    static let shared = ToolEngine()

    private(set) var jobs: [ToolJob] = []
    /// Settings on the page: outputs go to Iris's folder and onto the Shelf instead of
    /// next to the original.
    var saveToShelf: Bool { didSet { defaults.set(saveToShelf, forKey: Self.saveToShelfKey) } }

    @ObservationIgnored var shelf: @MainActor () -> ShelfStore? = { IrisServices.shared.shelf }
    @ObservationIgnored var transfers: @MainActor () -> TransferQueue? = { IrisServices.shared.transfers }
    @ObservationIgnored let defaults: UserDefaults
    /// A local job still running after this long gets a Transfers row (the sidebar shows it).
    @ObservationIgnored var transfersAfter: TimeInterval = 2
    /// Where outputs go when there's no Shelf (tests).
    @ObservationIgnored var fallbackFolder: URL?

    static let shelfGroup = "Tools"
    static let saveToShelfKey = "tools.saveToShelf"
    static let lastToolKey = "tools.lastTool"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        saveToShelf = defaults.bool(forKey: Self.saveToShelfKey)
    }

    // MARK: Options memory

    func values(for tool: IrisTool) -> ToolValues {
        ToolValues.resolved(tool.options, stored: defaults.dictionary(forKey: "tools.values.\(tool.id)") as? [String: String] ?? [:])
    }

    /// Remembers the last-used values (never a password).
    func remember(_ values: ToolValues, for tool: IrisTool) {
        var keep = values.raw
        for o in tool.options where o.isSecret { keep[o.id] = nil }
        defaults.set(keep, forKey: "tools.values.\(tool.id)")
        defaults.set(tool.id, forKey: Self.lastToolKey)
    }

    var lastToolId: String? { defaults.string(forKey: Self.lastToolKey) }

    // MARK: Running

    func latest(for toolId: String) -> ToolJob? { jobs.first { $0.toolId == toolId } }

    /// - Parameters:
    ///   - remember: keep these values as the tool's last-used (the page); instant actions and
    ///     watched folders run presets and leave the page's memory alone.
    ///   - toShelf: where outputs go for this run (nil: the page's switch, `saveToShelf`).
    @discardableResult
    func run(_ tool: IrisTool, on subject: ToolSubjectInfo, values: ToolValues,
             remember: Bool = true, toShelf: Bool? = nil) -> ToolJob {
        let toShelf = toShelf ?? saveToShelf
        let files = tool.accepts.matches(subject)
        let text = files.isEmpty && tool.accepts.text ? subject.textBody : nil
        let what = files.count == 1 ? files[0].lastPathComponent : files.isEmpty ? "text" : "\(files.count) files"
        let job = ToolJob(toolId: tool.id, title: "\(tool.title): \(what)")
        job.detail = "On this Mac"
        job.inputs = files
        jobs.insert(job, at: 0)
        if jobs.count > 24 { jobs.removeLast(jobs.count - 24) }
        if remember { self.remember(values, for: tool) }
        DebugLog.write("tools: run \(tool.id) on \(files.count) files\(text != nil ? " + text" : "")")

        execute(job, inputs: files, toShelf: toShelf) { engine, work in
            guard !files.isEmpty || text != nil else { throw ToolError.nothing("Nothing here this tool can use.") }
            return try await engine.runLocally(tool, files: files, text: text, values: values, work: work, job: job)
        }
        return job
    }

    /// The shared life of a job: a private work folder (always removed), a Transfers row after
    /// `transfersAfter`, outputs placed, results and failures on the job.
    private func execute(_ job: ToolJob, inputs: [URL], toShelf: Bool,
                         body: @escaping @MainActor (ToolEngine, URL) async throws -> ToolProduct) {
        let label = job.toolId
        job.task = Task { @MainActor [weak self] in
            guard let self else { return }
            let work = IrisPaths.temporary("tools")
            defer { try? FileManager.default.removeItem(at: work) }
            // Long jobs show in Transfers too (instant ones would only clutter it).
            let rowTimer = Task { @MainActor [weak self, weak job] in
                try? await Task.sleep(for: .seconds(self?.transfersAfter ?? 2))
                guard let self, let job, job.state == .running, !Task.isCancelled else { return }
                job.rowId = self.transfers()?.beginConvert(title: job.title, detail: job.detail, cancel: { [weak job] in job?.task?.cancel() })
                if let r = job.rowId { self.transfers()?.updateConvert(r, progress: job.progress) }
            }
            defer { rowTimer.cancel() }
            do {
                let product = try await body(self, work)
                try Task.checkCancellation()
                job.outputs = self.place(product.files, inputs: inputs, toShelf: toShelf)
                job.text = product.text
                job.swatches = product.swatches
                job.references = product.references + product.createdFolders.filter { !product.references.contains($0) }
                job.note = product.note
                job.moves = product.moves
                job.createdFolders = product.createdFolders
                job.copies = product.copies
                // Renamed Shelf tool outputs: their Shelf items follow (B-140).
                if !product.moves.isEmpty { self.shelf()?.followOwnedMoves(product.moves) }
                job.progress = 1
                job.state = .done
                job.detail = self.doneDetail(job)
                if let r = job.rowId {
                    self.transfers()?.finishConvert(r, outputs: job.outputs.map(\.url),
                                                    destination: job.outputs.contains { $0.inIrisFolder } ? "Shelf" : "Next to the original")
                }
                DebugLog.write("tools: \(label) done, \(job.outputs.count) outputs, \(job.failures.count) failed")
            } catch {
                let cancelled = error is CancellationError || Task.isCancelled
                job.state = cancelled ? .cancelled : .failed
                job.error = cancelled ? nil : Self.plain(error)
                job.detail = cancelled ? "Cancelled" : (job.error ?? "Failed")
                if let r = job.rowId { self.transfers()?.failConvert(r, cancelled ? CancellationError() : error) }
                DebugLog.write("tools: \(label) \(cancelled ? "cancelled" : "failed: \(job.error ?? "")")")
            }
        }
    }

    // MARK: Pipelines (Ask, I-130)

    /// One step of a pipeline: a registered tool and its (validated) values.
    struct Step: Sendable {
        let tool: IrisTool
        var values: ToolValues
    }

    static let pipelineId = "ask"

    /// Runs steps on this Mac, each on what the one before made: files it accepts (folders a
    /// step made are opened up), or its text when the next step takes text (transcribe →
    /// summarize). Only the last step's files are kept, placed next to the ORIGINAL inputs
    /// they came from (or on the Shelf); everything in between stays in the work folder and is
    /// removed. One job, one progress bar, one Transfers row, one Cancel.
    @discardableResult
    func runPipeline(_ steps: [Step], on subject: ToolSubjectInfo, title: String? = nil, toShelf: Bool? = nil) -> ToolJob {
        let toShelf = toShelf ?? saveToShelf
        let first = steps.first
        let originals = first.map { $0.tool.accepts.matches(subject) } ?? []
        let name = title ?? steps.map(\.tool.title).joined(separator: " → ")
        let job = ToolJob(toolId: Self.pipelineId, title: name)
        job.detail = "On this Mac"
        job.inputs = originals
        jobs.insert(job, at: 0)
        if jobs.count > 24 { jobs.removeLast(jobs.count - 24) }
        DebugLog.write("tools: pipeline \(steps.map(\.tool.id).joined(separator: ">")) on \(originals.count) files")
        execute(job, inputs: originals, toShelf: toShelf) { engine, work in
            guard let first else { throw ToolError.nothing("The plan has no steps.") }
            var files = originals
            var text: String? = files.isEmpty && first.tool.accepts.text ? subject.textBody : nil
            // Where each file came from: an original input.
            var origin: [String: URL] = Dictionary(originals.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            var product = ToolProduct()
            let span = 1 / Double(steps.count)
            for (i, step) in steps.enumerated() {
                try Task.checkCancellation()
                if i > 0 {
                    (files, text) = try Self.handOff(product, to: step.tool, origin: &origin, stepNumber: i + 1)
                }
                guard !files.isEmpty || text != nil else { throw ToolError.nothing("Nothing here \(step.tool.title) can use.") }
                job.detail = steps.count > 1 ? "Step \(i + 1) of \(steps.count): \(step.tool.title)" : "On this Mac"
                let dir = work.appendingPathComponent("step-\(i + 1)", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var p = try await engine.runLocally(step.tool, files: files, text: text, values: step.values, work: dir, job: job,
                                                    base: Double(i) * span, span: span)
                // Anchor every file to the original it came from.
                for k in p.files.indices {
                    let a = p.files[k].anchor ?? files.first
                    let o = a.flatMap { origin[$0.path] } ?? originals.first
                    p.files[k].anchor = o
                    if let o { origin[p.files[k].url.path] = o }
                }
                product = p
            }
            return product
        }
        return job
    }

    /// What step n gets from step n−1: its text when the step takes text, else the files it
    /// accepts (folders opened up). Throws in plain words when there's nothing it can use.
    static func handOff(_ product: ToolProduct, to tool: IrisTool, origin: inout [String: URL],
                        stepNumber: Int) throws -> (files: [URL], text: String?) {
        if tool.accepts.text, let t = product.text, !t.isEmpty { return ([], t) }
        var made: [URL] = []
        for f in product.files {
            if DropClassifier.isDirectory(f.url), !tool.accepts.kinds.contains(.folder) {
                for (inner, _) in ToolSupport.expand([f.url]) {
                    made.append(inner)
                    origin[inner.path] = origin[f.url.path]
                }
            } else {
                made.append(f.url)
            }
        }
        let files = tool.accepts.matches(ToolSubjectInfo(files: made))
        guard !files.isEmpty else {
            throw ToolError.nothing("Step \(stepNumber), \(tool.title), can't use what step \(stepNumber - 1) made.")
        }
        return (files, nil)
    }

    func cancel(_ job: ToolJob) { job.task?.cancel() }

    private func progressSink(_ job: ToolJob, base: Double = 0, span: Double = 1) -> @Sendable (Double) -> Void {
        { [weak self, weak job] p in
            Task { @MainActor in
                guard let job, job.state == .running else { return }
                let v = min(1, max(job.progress, base + span * p))
                job.progress = v
                if let r = job.rowId { self?.transfers()?.updateConvert(r, progress: v) }
            }
        }
    }

    private func runLocally(_ tool: IrisTool, files: [URL], text: String?, values: ToolValues, work: URL,
                            job: ToolJob, base: Double = 0, span total: Double = 1) async throws -> ToolProduct {
        if let problem = tool.requirement.problem { throw ToolError.missing(problem) }
        if tool.mode == .together || files.isEmpty {
            return try await tool.run(ToolCall(files: files, text: text, values: values, workDir: work,
                                               progress: progressSink(job, base: base, span: total)))
        }
        var product = ToolProduct()
        var firstError: Error?
        for (i, f) in files.enumerated() {
            try Task.checkCancellation()
            let sub = work.appendingPathComponent(String(i), isDirectory: true)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let span = total / Double(files.count)
            do {
                var p = try await tool.run(ToolCall(files: [f], text: nil, values: values, workDir: sub,
                                                    progress: progressSink(job, base: base + Double(i) * span, span: span)))
                if files.count > 1, let t = p.text { p.text = "— \(f.lastPathComponent) —\n\(t)" }
                if files.count > 1, let n = p.note { p.note = files.count <= 3 ? "\(f.lastPathComponent): \(n)" : nil }
                product = product + p
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                firstError = firstError ?? error
                job.failures.append("\(f.lastPathComponent): \(Self.plain(error))")
            }
            progressSink(job, base: base, span: total)(Double(i + 1) / Double(files.count))
        }
        if product.files.isEmpty, product.text == nil, product.references.isEmpty, let firstError {
            // Nothing worked: one file → its own message; many → how many and the first reason.
            if files.count == 1 { throw firstError }
            throw ToolError.failed("None of the \(files.count) files worked. \(Self.plain(firstError))")
        }
        return product
    }

    // MARK: Placing outputs

    /// Next to the input it came from (a free name; never replaces anything). Iris's
    /// folder + the Shelf when asked to, when there's no input (QR code), or when that
    /// folder can't take it (read-only, or Iris's own temp/Shelf folders).
    func place(_ files: [ToolProduct.File], inputs: [URL], toShelf: Bool? = nil) -> [ToolOutput] {
        let fm = FileManager.default
        let saveToShelf = toShelf ?? self.saveToShelf
        var out: [ToolOutput] = []
        for f in files {
            if !saveToShelf, let anchor = f.anchor ?? inputs.first, let placed = placeNext(to: anchor, f.url) {
                out.append(placed)
                continue
            }
            if let shelf = shelf() {
                if let item = shelf.addOwnedFiles([f.url], group: Self.shelfGroup).first, let u = item.fileURL {
                    out.append(ToolOutput(url: u, inIrisFolder: true, shelfItemId: item.id))
                }
            } else {
                let keep = fallbackFolder ?? IrisPaths.temporary("tools-out")
                let dest = IrisPaths.unique(f.url.lastPathComponent, in: keep)
                if (try? fm.moveItem(at: f.url, to: dest)) != nil { out.append(ToolOutput(url: dest, inIrisFolder: true)) }
            }
        }
        return out
    }

    private func placeNext(to anchor: URL, _ url: URL) -> ToolOutput? {
        let dir = anchor.deletingLastPathComponent()
        guard Self.canWrite(dir) else { return nil }
        // `moveItem` never replaces an existing file; a lost race just tries the next name.
        for _ in 0..<5 {
            let dest = ToolNames.free(url.lastPathComponent, in: dir)
            if (try? FileManager.default.moveItem(at: url, to: dest)) != nil { return ToolOutput(url: dest, inIrisFolder: false) }
        }
        return nil
    }

    /// A folder outputs may go into: writable, and not one of Iris's own.
    static func canWrite(_ dir: URL) -> Bool {
        if isIrisOwned(dir) { return false }
        return FileManager.default.isWritableFile(atPath: dir.path)
    }

    /// Inside Iris's own folders (Application Support/Iris: the Shelf's copies; its temp folder).
    nonisolated static func isIrisOwned(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let own = [IrisPaths.support.path, FileManager.default.temporaryDirectory.appendingPathComponent("Iris").path]
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
        return own.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    // MARK: After a run

    /// An output next to the original goes on the Shelf as a reference (I-26: never a copy).
    func addToShelf(_ output: ToolOutput, of job: ToolJob) {
        guard output.shelfItemId == nil, let shelf = shelf(),
              let item = shelf.add(.files([output.url]), group: Self.shelfGroup).first,
              let i = job.outputs.firstIndex(where: { $0.id == output.id }) else { return }
        job.outputs[i].shelfItemId = item.id
    }

    /// A text result (info, checksums, word count…) saved as a .txt, placed like any output.
    func saveText(of job: ToolJob) {
        guard let t = job.text else { return }
        let dir = IrisPaths.temporary("tools-text")
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = job.inputs.count == 1 ? "\(ToolNames.stem(job.inputs[0])) (\(ToolRegistry.tool(job.toolId)?.title.lowercased() ?? "result"))" : (ToolRegistry.tool(job.toolId)?.title ?? "Result")
        let url = dir.appendingPathComponent(ToolNames.safe(base) + ".txt")
        guard (try? Data(t.utf8).write(to: url)) != nil else { return }
        job.outputs += place([ToolProduct.File(url: url, anchor: job.inputs.first)], inputs: job.inputs)
    }

    /// Undo a rename / new folder.
    func undo(_ job: ToolJob) {
        guard job.canUndo else { return }
        do {
            if !job.moves.isEmpty {
                try FileTools.undo(job.moves)
                shelf()?.followOwnedMoves(job.moves.map { ToolMove(from: $0.to, to: $0.from) })
            }
            let fm = FileManager.default
            // "Copy in": only Iris's copies go (to the Trash); anything added since stays (B-142).
            for c in job.copies where fm.fileExists(atPath: c.path) { try? fm.trashItem(at: c, resultingItemURL: nil) }
            for d in job.createdFolders {
                let left = ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0 != ".DS_Store" }
                if left.isEmpty { try? fm.removeItem(at: d) }
            }
            job.undone = true
            job.detail = "Undone"
        } catch {
            job.error = Self.plain(error)
        }
    }

    private func doneDetail(_ job: ToolJob) -> String {
        if !job.failures.isEmpty { return "\(job.failures.count) didn't work" }
        if let n = job.note { return n }
        if job.outputs.isEmpty { return job.text != nil ? "Done" : "Nothing made" }
        let shelf = job.outputs.allSatisfy(\.inIrisFolder)
        let what = job.outputs.count == 1 ? job.outputs[0].url.lastPathComponent : "\(job.outputs.count) files"
        return shelf ? "\(what) · on the Shelf" : "\(what) · next to the original"
    }

    /// Plain words with a next step (PlainError, I-105); a tool's own message stays as it is.
    static func plain(_ error: Error) -> String {
        if let e = error as? ToolError { return e.localizedDescription }
        return PlainError.describe(error)
    }
}
