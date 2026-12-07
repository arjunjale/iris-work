import AppKit
import Foundation

// One vocabulary for "do this with these files", shared by instant actions on the
// droplet (a modifier held at drop time, DECISIONS I-46) and watched-folder rules
// (I-47). A spec is a value (Codable, stored in ActionPrefs); `ActionRunner` runs it.

/// The modifier keys an instant action can sit on.
enum ActionModifier: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case command, option, shift, control
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .command: "⌘"
        case .option: "⌥"
        case .shift: "⇧"
        case .control: "⌃"
        }
    }

    var title: String {
        switch self {
        case .command: "Command"
        case .option: "Option"
        case .shift: "Shift"
        case .control: "Control"
        }
    }

    var flag: NSEvent.ModifierFlags {
        switch self {
        case .command: .command
        case .option: .option
        case .shift: .shift
        case .control: .control
        }
    }

    /// The four keys that matter, nothing else (caps lock, fn, numeric pad…).
    static let relevant: NSEvent.ModifierFlags = [.command, .option, .shift, .control]

    /// The held modifier that picks the action. Several held: ⌘ wins, then ⌥, ⇧, ⌃
    /// (combinations aren't separate actions — one key, one action).
    static func held(_ flags: NSEvent.ModifierFlags) -> ActionModifier? {
        let f = flags.intersection(relevant)
        return [ActionModifier.command, .option, .shift, .control].first { f.contains($0.flag) }
    }
}

/// What a spec does.
enum IrisActionKind: String, CaseIterable, Codable, Hashable, Sendable {
    /// Unassigned: the droplet's default routing (I-28: the Shelf).
    case none
    case shelf
    /// The kind's default conversion (ActionPrefs › convert defaults), results next to the originals.
    case convert
    /// One specific tool with its preset (`toolId` + `toolValues`).
    case tool
    /// Move the file into `folder` (watched folders), under a free name.
    case move
    /// AirDrop picker (NSSharingService .sendViaAirDrop).
    case airdrop

    var title: String {
        switch self {
        case .none: "Default (Shelf)"
        case .shelf: "Add to Shelf"
        case .convert: "Convert"
        case .tool: "Tool"
        case .move: "Move to folder"
        case .airdrop: "AirDrop"
        }
    }
}

/// A tool with its option values (missing values = the tool's defaults).
struct ToolPreset: Codable, Hashable, Sendable {
    var toolId: String
    var values: [String: String] = [:]

    var tool: IrisTool? { ToolRegistry.tool(toolId) }

    /// The tool's options resolved with this preset on top (unknown values dropped).
    func resolvedValues(for tool: IrisTool) -> ToolValues { ToolValues.resolved(tool.options, stored: values) }
}

struct IrisActionSpec: Codable, Hashable, Sendable {
    var kind: IrisActionKind
    /// `.tool`: which tool and its values.
    var tool: ToolPreset?
    /// `.tool` / `.convert`: outputs go to Iris's folder and onto the Shelf instead of
    /// next to the original (nil/false = next to the original).
    var resultsToShelf: Bool?
    /// `.move`: the destination folder (`~` allowed).
    var folder: String?

    static let none = IrisActionSpec(kind: .none)
    static let shelf = IrisActionSpec(kind: .shelf)
    static let convert = IrisActionSpec(kind: .convert)
    static let airdrop = IrisActionSpec(kind: .airdrop)
    static func tool(_ id: String, _ values: [String: String] = [:], toShelf: Bool = false) -> IrisActionSpec {
        .init(kind: .tool, tool: ToolPreset(toolId: id, values: values), resultsToShelf: toShelf ? true : nil)
    }
    static func move(to folder: String) -> IrisActionSpec { .init(kind: .move, folder: folder) }

    var isNone: Bool { kind == .none }

    /// Short, for the droplet caption ("Compress image").
    var title: String {
        switch kind {
        case .tool:
            if let t = tool?.tool { resultsToShelf == true ? "\(t.title) → Shelf" : t.title } else { "Tool" }
        case .move: "Move to \(folder.map { ($0 as NSString).lastPathComponent } ?? "folder")"
        default: kind.title
        }
    }

    /// While it runs (the droplet's busy caption).
    var busyCaption: String {
        switch kind {
        case .none, .shelf: "Keeping it…"
        case .convert, .tool: "Working…"
        case .move: "Moving…"
        case .airdrop: "AirDrop…"
        }
    }

    /// The IrisActions target for kinds that run through it.
    var dropTarget: DropTarget? {
        switch kind {
        case .shelf: .shelf
        default: nil
        }
    }
}

/// What the droplet says while a drag is on: "Drop to keep", or the held modifier's
/// action ("⌥ Compress image"), updated live as modifiers change.
enum DropletCaption {
    @MainActor
    static func melting(kind: InkKind, modifiers: NSEvent.ModifierFlags, dragKinds: Set<DragKind>,
                        prefs: ActionPrefs? = nil) -> String {
        let prefs = prefs ?? .shared
        if let m = ActionModifier.held(modifiers) {
            let spec = prefs.action(for: m)
            if !spec.isNone { return "\(m.symbol) \(prefs.title(of: spec, dragKinds: dragKinds))" }
        }
        return "Drop to keep"
    }
}
