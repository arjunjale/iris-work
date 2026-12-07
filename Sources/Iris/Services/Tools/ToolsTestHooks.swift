import AppKit
import Foundation

/// `iris-ctl tools-…`: drive the Tools page without a pointer (programs/iris/TESTING.md).
///   tools-files <path…>      show the Tools page with these files as the subject (nothing runs)
///   tools-text <text…>       …with this text as the subject
///   tools-filter [query…]    type into the tool search (no args: clear it)
///   tools-pick <tool id>     select a tool (ids: ToolRegistry, e.g. image.resize)
///   tools-set <key> <value>  set an option of the selected tool
///   tools-run                run the selected tool — only when every subject file is named
///                            iris-test-* (synthetic inputs; outputs land next to them)
///   tools-save shelf|next    where results go
///   tools-cancel             cancel the selected tool's running job
///   tools-ask <words…>       type into Ask and plan (Return); nothing runs unless the plan is an answer
///                            and every subject file is iris-test-*
///   tools-ask-run            Return on the plan (twice for in-place plans) — only on iris-test-* files
///   tools-ask-planner keywords|model|auto   which planner Ask uses (not persisted)
///   tools-ask-focus          focus the Ask field (as ⌘K does)
///   tools-ask-clear          Esc out of Ask
///   tools-ask-state          one `ask:` line in iris.log
@MainActor
enum ToolsTestHooks {
    static func handle(_ command: String, args: [String]) -> Bool {
        let ui = ToolsUI.shared
        switch command {
        case "tools-files":
            ui.injected = DropPayload.files(args.map { URL(fileURLWithPath: $0) })
            showPage()
        case "tools-text":
            ui.injected = DropPayload.text(args.joined(separator: " "))
            showPage()
        case "tools-filter":
            ui.query = args.joined(separator: " ")
            ui.selectedId = nil
        case "tools-pick":
            ui.selectedId = args.first
        case "tools-set":
            guard args.count >= 2, let tool = selected(ui) else { return false }
            ui.set(args[0], args.dropFirst().joined(separator: " "), for: tool)
        case "tools-run":
            guard let tool = selected(ui) else { return false }
            let synthetic = !ui.subject.files.isEmpty && ui.subject.files.allSatisfy(TestHooks.isSynthetic)
            guard synthetic || (ui.subject.files.isEmpty && ui.subject.text?.hasPrefix(TestHooks.testPrefix) == true) else {
                DebugLog.write("test hook: tools-run refused (only on \(TestHooks.testPrefix)* inputs)")
                return true
            }
            ui.run(tool)
        case "tools-save":
            ui.engine.saveToShelf = args.first == "shelf"
        case "tools-ask":
            // Answers run by themselves once planned: only on synthetic inputs (or none).
            guard ui.subject.isEmpty || syntheticSubject(ui) else {
                DebugLog.write("test hook: tools-ask refused (only on \(TestHooks.testPrefix)* inputs)")
                return true
            }
            ui.ask.text = args.joined(separator: " ")
            ui.ask.submit(subject: ui.subject)
        case "tools-ask-run":
            guard syntheticSubject(ui) else {
                DebugLog.write("test hook: tools-ask-run refused (only on \(TestHooks.testPrefix)* inputs)")
                return true
            }
            ui.ask.run(subject: ui.subject)
        case "tools-ask-planner":
            switch args.first {
            case "keywords": ui.ask.plannerOverride = KeywordPlanner(languageModel: TextTools.languageModelProblem == nil)
            case "model": ui.ask.plannerOverride = AppleIntelligencePlanner()
            default: ui.ask.plannerOverride = nil
            }
        case "tools-ask-focus":
            ui.askFocusRequest += 1
        case "tools-ask-clear":
            ui.ask.clear()
        case "tools-ask-state":
            DebugLog.write(ui.ask.stateLine)
        case "tools-cancel":
            if let tool = selected(ui), let job = ui.engine.latest(for: tool.id) { ui.engine.cancel(job) }
        default:
            return false
        }
        DebugLog.write("test hook: \(command) (\(args.count) args)") // args can be paths or text: not logged
        return true
    }

    private static func selected(_ ui: ToolsUI) -> IrisTool? { ui.selected(in: ui.visibleTools()) }

    private static func syntheticSubject(_ ui: ToolsUI) -> Bool {
        (!ui.subject.files.isEmpty && ui.subject.files.allSatisfy(TestHooks.isSynthetic))
            || (ui.subject.files.isEmpty && ui.subject.text?.hasPrefix(TestHooks.testPrefix) == true)
    }

    /// Through the island's own `island-page` hook (IslandFeatures owns opening).
    private static func showPage() {
        DistributedNotificationCenter.default().postNotificationName(
            IrisControl.name, object: "island-page", userInfo: ["args": ["tools"]], deliverImmediately: true)
    }
}

