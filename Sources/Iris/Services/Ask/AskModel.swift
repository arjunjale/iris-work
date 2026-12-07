import Foundation
import Observation

/// The Tools page's "Ask about this" (DECISIONS I-130): plain words → a checked plan of
/// registered tools → one pipeline job. Lives as long as the page's state (ToolsUI).
@MainActor @Observable
final class AskModel {
    enum Phase: Equatable {
        case idle
        case thinking
        /// A plan (or no plan, with suggestions) is on show.
        case planned
        /// Waiting for the explicit second Return / click on a plan that changes files in place.
        case confirming
        case running
        case finished
    }

    static let useModelKey = "tools.ask.useModel"

    var text = ""
    private(set) var phase: Phase = .idle
    private(set) var plan: AskPlan?
    /// The words the plan was made from (Return on unchanged words runs it).
    private(set) var asked = ""
    private(set) var job: ToolJob?
    /// Why the keyword planner was used, when it was ("Apple Intelligence is off").
    private(set) var fallbackNote: String?

    @ObservationIgnored let engine: ToolEngine
    /// Tests: a fixed planner (fake or keywords). Nil: Apple Intelligence when usable, else keywords.
    @ObservationIgnored var plannerOverride: (any AskPlanning)?
    @ObservationIgnored var useModel: () -> Bool = { IrisPrefs.bool(AskModel.useModelKey) }
    @ObservationIgnored var modelProblem: @MainActor () -> String? = { TextTools.languageModelProblem }
    @ObservationIgnored private var planning: Task<Void, Never>?

    init(engine: ToolEngine) { self.engine = engine }

    var isActive: Bool { phase != .idle }
    var isStale: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines) != asked }

    // MARK: Planning

    /// Plans `text` for `subject` (Return in the Ask field). Return again on the same words runs it.
    func submit(subject: ToolSubjectInfo) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { clear(); return }
        if !isStale, let plan, plan.isRunnable, phase == .planned || phase == .confirming {
            _ = run(subject: subject)
            return
        }
        planning?.cancel()
        asked = request
        phase = .thinking
        plan = nil
        job = nil
        fallbackNote = nil
        DebugLog.write("ask: planning (\(request.count) chars) for \(AskCatalog.describe(subject))")
        planning = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.makePlan(request, subject: subject)
            guard !Task.isCancelled, self.asked == request else { return }
            self.plan = result
            self.phase = .planned
            DebugLog.write("ask: plan \(result.steps.map(\.toolId).joined(separator: " > ")) intent=\(result.intent.rawValue) "
                           + "source=\(result.source.rawValue) problems=\(result.problems.count) adjustments=\(result.adjustments.count)")
            if result.answersInline { _ = self.run(subject: subject) }
        }
    }

    func makePlan(_ request: String, subject: ToolSubjectInfo) async -> AskPlan {
        let context = AskContext(request: request, subject: subject)
        let base: (IrisTool) -> ToolValues = { [engine] in engine.values(for: $0) }
        if let p = plannerOverride {
            return await plan(with: p, context, subject: subject, base: base)
        }
        let problem = modelProblem()
        let keywords = KeywordPlanner(languageModel: problem == nil)
        guard useModel() else {
            fallbackNote = "Apple Intelligence is off for Ask (Settings › Shelf & Tools): matched by keywords."
            return await plan(with: keywords, context, subject: subject, base: base)
        }
        if let problem {
            fallbackNote = "\(problem) Matched by keywords instead."
            return await plan(with: keywords, context, subject: subject, base: base)
        }
        let model = await plan(with: AppleIntelligencePlanner(), context, subject: subject, base: base)
        if model.isRunnable { return model }
        // No plan, or one that didn't check out: keywords, saying so; else the model's answer.
        let fallback = await plan(with: keywords, context, subject: subject, base: base)
        guard fallback.isRunnable else { return model }
        fallbackNote = model.problems.first.map { "Apple Intelligence's plan didn't check out (\($0)) — matched by keywords." }
            ?? "Apple Intelligence found no tool for that — this is the closest match by keywords."
        return fallback
    }

    private func plan(with planner: any AskPlanning, _ context: AskContext, subject: ToolSubjectInfo,
                      base: (IrisTool) -> ToolValues) async -> AskPlan {
        let candidates = AskCatalog.candidates(for: subject, request: context.request)
        do {
            var draft = try await planner.draft(for: context, candidates: candidates)
            var dropped: [String] = []
            if planner.source == .model { (draft, dropped) = AppleIntelligencePlanner.trimUnrequested(draft, request: context.request) }
            var p = AskValidator.validate(draft, subject: subject, source: planner.source, base: base)
            p.adjustments += dropped.map { "Left out \($0): you didn't ask for it." }
            if !p.isRunnable { p.suggestions = Self.suggestions(context.request, subject: subject) }
            return p
        } catch {
            var p = AskPlan(intent: .unsupported, steps: [], note: ToolEngine.plain(error), source: planner.source)
            p.problems = [ToolEngine.plain(error)]
            p.suggestions = Self.suggestions(context.request, subject: subject)
            return p
        }
    }

    /// Up to five tools whose words match, that work on the subject.
    nonisolated static func suggestions(_ request: String, subject: ToolSubjectInfo) -> [String] {
        let w = AskCatalog.words(request)
        return AskCatalog.tools.filter { subject.isEmpty || $0.accepts.applies(to: subject) }
            .map { ($0, AskCatalog.score($0, w)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
            .prefix(5).map(\.0.id)
    }

    // MARK: Editing chips

    func set(step: Int, option: String, value: String) {
        guard var p = plan, let i = p.steps.firstIndex(where: { $0.id == step }),
              let o = p.steps[i].tool.options.first(where: { $0.id == option }) else { return }
        switch AskValidator.check(value, for: o) {
        case .ok(let v), .adjusted(let v, _):
            p.steps[i].values[option] = v
            if !p.steps[i].setByRequest.contains(option) { p.steps[i].setByRequest.append(option) }
        case .rejected: return
        }
        plan = p
        if phase == .confirming || phase == .finished { phase = .planned }
    }

    // MARK: Running

    enum RunResult: Equatable { case ran, needsConfirm, notRunnable }

    /// Runs the plan as one pipeline. A plan that changes files in place needs two calls: the
    /// first arms the confirm (I-131), the second runs.
    @discardableResult
    func run(subject: ToolSubjectInfo) -> RunResult {
        guard let plan, plan.isRunnable, !subject.isEmpty else { return .notRunnable }
        if let job, job.state == .running { return .ran }
        if plan.needsConfirm, phase != .confirming {
            phase = .confirming
            DebugLog.write("ask: waiting for confirm (in place)")
            return .needsConfirm
        }
        let title = plan.steps.count == 1 ? nil : "Ask: " + plan.steps.map(\.tool.title).joined(separator: " → ")
        let job = engine.runPipeline(plan.engineSteps, on: subject, title: title)
        self.job = job
        phase = .running
        DebugLog.write("ask: running \(plan.steps.count) step(s)")
        if plan.needsConfirm {
            Task { @MainActor in
                await job.task?.value
                guard job.canUndo else { return }
                let n = job.moves.count
                UndoCenter.shared.register("Renamed \(n) file\(n == 1 ? "" : "s")", scope: "tools") { [engine] in
                    if job.canUndo { engine.undo(job) }
                }
            }
        }
        Task { @MainActor [weak self] in
            await job.task?.value
            guard let self, self.job === job else { return }
            self.phase = .finished
        }
        return .ran
    }

    func cancel() {
        if let job, job.state == .running { engine.cancel(job); return }
        if phase == .confirming { phase = .planned; return }
        clear()
    }

    func clear() {
        planning?.cancel()
        text = ""
        asked = ""
        plan = nil
        job = nil
        fallbackNote = nil
        phase = .idle
    }

    /// One line for `iris-ctl tools-ask-state`.
    var stateLine: String {
        let steps = plan?.steps.map { s in
            s.toolId + "(" + s.setByRequest.map { "\($0)=\(s.values[$0])" }.joined(separator: ",") + ")"
        }.joined(separator: " > ") ?? "-"
        return "ask: phase=\(phase) source=\(plan?.source.rawValue ?? "-") intent=\(plan?.intent.rawValue ?? "-") steps=\(steps) "
            + "problems=\(plan?.problems.count ?? 0) job=\(job.map { "\($0.state)" } ?? "-") outputs=\(job?.outputs.count ?? 0) "
            + "text=\(job?.text?.count ?? 0) fallback=\(fallbackNote == nil ? "no" : "yes")"
    }
}
