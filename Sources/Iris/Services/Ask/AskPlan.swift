import Foundation

// Ask (DECISIONS I-130/I-131): a planner proposes an `AskDraft` (untrusted: it may come from a
// language model), `AskValidator` turns it into an `AskPlan` that can only contain registered
// tools with values that fit each tool's options. Nothing runs from a draft directly.

enum AskIntent: String, Sendable, CaseIterable {
    /// Make or change files.
    case run
    /// A question about the content: the plan's last step yields text, shown inline.
    case answer
    /// Nothing Iris has can do it.
    case unsupported
}

/// What a planner proposes. Every field is untrusted.
struct AskDraft: Equatable, Sendable {
    struct Step: Equatable, Sendable {
        var tool: String
        var options: [String: String] = [:]
    }

    var intent: AskIntent
    var steps: [Step]
    var note = ""
}

/// A checked plan: registered tools only, values that fit, steps that chain.
struct AskPlan: Equatable, Sendable {
    enum Source: String, Sendable {
        case model = "Apple Intelligence"
        case keywords = "Matched by keywords"
        case test = "Test planner"
    }

    struct Step: Identifiable, Equatable, Sendable {
        let id: Int
        let toolId: String
        var values: ToolValues
        /// The options the request set (shown as chips first; the rest are defaults).
        var setByRequest: [String]

        var tool: IrisTool { AskCatalog.tool(toolId)! }

        static func == (a: Step, b: Step) -> Bool {
            a.id == b.id && a.toolId == b.toolId && a.values == b.values && a.setByRequest == b.setByRequest
        }
    }

    var intent: AskIntent
    var steps: [Step]
    var note: String
    var source: Source
    /// Why it can't run (unknown tool, steps that don't chain…).
    var problems: [String] = []
    /// What the validator changed (an unknown option dropped, a number clamped…).
    var adjustments: [String] = []
    /// Tools to offer when there's no plan (ids).
    var suggestions: [String] = []

    var isRunnable: Bool { problems.isEmpty && !steps.isEmpty && intent != .unsupported }
    /// Renames / moves in place: an explicit confirm before running (I-131).
    var needsConfirm: Bool { steps.contains { $0.tool.inPlace } }
    /// Text questions run as soon as they're planned (they only read and show text).
    var answersInline: Bool { intent == .answer && isRunnable && !needsConfirm }

    var engineSteps: [ToolEngine.Step] { steps.map { ToolEngine.Step(tool: $0.tool, values: $0.values) } }
}

enum AskValidator {
    static let maxSteps = 4
    static let maxText = 500

    /// - Parameter base: a tool's starting values (the page passes its remembered ones; never a password).
    static func validate(_ draft: AskDraft, subject: ToolSubjectInfo, source: AskPlan.Source,
                         base: (IrisTool) -> ToolValues = { ToolValues.resolved($0.options, stored: [:]) }) -> AskPlan {
        var plan = AskPlan(intent: draft.intent, steps: [], note: String(draft.note.prefix(240)), source: source)
        if draft.intent == .unsupported || draft.steps.isEmpty {
            plan.intent = .unsupported
            if plan.note.isEmpty { plan.note = "None of Iris's tools does that." }
            return plan
        }
        if draft.steps.count > maxSteps {
            plan.problems.append("That's \(draft.steps.count) steps; a plan can have at most \(maxSteps).")
            return plan
        }
        var kinds = Set(subject.kinds)
        var previous: IrisTool?
        for (i, d) in draft.steps.enumerated() {
            guard let tool = AskCatalog.tool(d.tool) else {
                // Never invent tools: anything not registered (or a Send target) stops the plan.
                plan.problems.append("“\(String(d.tool.prefix(40)))” isn't one of Iris's tools.")
                continue
            }
            if let prev = previous {
                if !AskCatalog.chains(prev, into: tool, input: kinds) {
                    plan.problems.append("\(tool.title) can't take what \(prev.title) makes.")
                }
            } else if !tool.accepts.applies(to: subject) {
                plan.problems.append("\(tool.title) doesn't work on \(AskCatalog.describe(subject)).")
            }
            if tool.inPlace, draft.steps.count > 1 {
                plan.problems.append("\(tool.title) changes files where they are, so it has to be a plan of its own.")
            }
            var values = base(tool)
            var set: [String] = []
            for key in d.options.keys.sorted() {
                let raw = d.options[key] ?? ""
                guard let option = tool.options.first(where: { $0.id == key }) else {
                    plan.adjustments.append("\(tool.title) has no “\(String(key.prefix(30)))” option: ignored.")
                    continue
                }
                switch check(raw, for: option) {
                case .ok(let v):
                    values[key] = v
                    set.append(key)
                case .adjusted(let v, let why):
                    values[key] = v
                    set.append(key)
                    plan.adjustments.append("\(tool.title) › \(option.title): \(why)")
                case .rejected(let why):
                    plan.adjustments.append("\(tool.title) › \(option.title): \(why)")
                }
            }
            plan.steps.append(AskPlan.Step(id: i, toolId: tool.id, values: values, setByRequest: set))
            kinds = AskCatalog.outputKinds(tool, from: kinds)
            previous = tool
        }
        // An answer shows text: its last step doesn't also save a file.
        if plan.intent == .answer, var last = plan.steps.last, last.tool.options.contains(where: { $0.id == "save" }) {
            last.values["save"] = "0"
            plan.steps[plan.steps.count - 1] = last
        }
        return plan
    }

    enum Check: Equatable {
        case ok(String)
        case adjusted(String, String)
        case rejected(String)
    }

    /// One value against one option's schema.
    static func check(_ raw: String, for option: ToolOption) -> Check {
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch option.kind {
        case .secret:
            return .rejected("passwords are never set by a plan; type it yourself.")
        case .choice(let choices):
            if choices.contains(where: { $0.id == v }) { return .ok(v) }
            let l = v.lowercased()
            if let c = choices.first(where: { $0.id.lowercased() == l || $0.title.lowercased() == l }) { return .ok(c.id) }
            // "1600px", "50%", "5 s" → the bare number when that's a choice.
            let digits = l.filter { $0.isNumber || $0 == "." }
            if !digits.isEmpty, let c = choices.first(where: { $0.id == digits }) { return .ok(c.id) }
            return .rejected("“\(String(v.prefix(30)))” isn't one of its choices; kept \(choices.first { $0.id == option.defaultValue }?.title ?? option.defaultValue).")
        case .number(let lo, let hi, _):
            let digits = v.prefix { $0.isNumber || $0 == "-" || $0 == "." }
            guard let d = Double(digits) else { return .rejected("“\(String(v.prefix(30)))” isn't a number.") }
            let n = Int(d.rounded())
            if n < lo { return .adjusted(String(lo), "raised to the minimum, \(lo).") }
            if n > hi { return .adjusted(String(hi), "lowered to the maximum, \(hi).") }
            return .ok(String(n))
        case .text:
            if v.count > maxText { return .adjusted(String(v.prefix(maxText)), "shortened to \(maxText) characters.") }
            return .ok(v)
        case .toggle:
            switch v.lowercased() {
            case "1", "true", "yes", "on": return .ok("1")
            case "0", "false", "no", "off": return .ok("0")
            default: return .rejected("“\(String(v.prefix(20)))” isn't on or off.")
            }
        }
    }
}
