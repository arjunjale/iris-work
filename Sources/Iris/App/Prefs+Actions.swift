import AppKit
import Foundation
import Observation

/// Preferences for instant actions (a modifier held while dropping on the droplet,
/// DECISIONS I-46) and watched-folder automation (I-47). UserDefaults (`com.example.iris.work`),
/// read live. Settings › Drop & Actions and › Automation bind to these; nothing here draws UI.
///
/// | Key | Type | Default |
/// |---|---|---|
/// | `actions.instant.enabled` | Bool | `true` — modifiers pick an action on the droplet |
/// | `actions.modifier.command` | JSON `IrisActionSpec` | Zip (next to the originals) |
/// | `actions.modifier.option` | JSON `IrisActionSpec` | Convert (the kind's default below) |
/// | `actions.modifier.shift` | JSON `IrisActionSpec` | Strip image metadata |
/// | `actions.modifier.control` | JSON `IrisActionSpec` | AirDrop |
/// | `actions.convert.image` | JSON `ToolPreset` | `image.compress` JPEG, quality 72 |
/// | `actions.convert.raw` | JSON `ToolPreset` | `image.convert` JPEG, quality 90 |
/// | `actions.convert.video` | JSON `ToolPreset` | `video.compress` H.264, balanced, 1080p |
/// | `actions.convert.pdf` | JSON `ToolPreset` | `pdf.compress` medium |
/// | `actions.convert.<audio/document/archive/folder/other>` | JSON `ToolPreset` | none (not converted) |
/// | `automation.paused` | Bool | `false` (nothing runs anyway: no rules) |
/// | `automation.rules` | JSON `[WatchRule]` | `[]` — no rules; presets are offered, all off |
///
/// A key that's missing or doesn't decode falls back to its default.
@Observable @MainActor
final class ActionPrefs {
    static let shared = ActionPrefs()

    enum Key {
        static let instantEnabled = "actions.instant.enabled"
        static func modifier(_ m: ActionModifier) -> String { "actions.modifier.\(m.rawValue)" }
        static func convert(_ k: ToolFileKind) -> String { "actions.convert.\(k.rawValue)" }
        static let automationPaused = "automation.paused"
        static let rules = "automation.rules"
    }

    static let defaultModifierActions: [ActionModifier: IrisActionSpec] = [
        .command: .tool("files.zip"),
        .option: .convert,
        .shift: .tool("image.strip"),
        .control: .airdrop,
    ]

    static let defaultConvert: [ToolFileKind: ToolPreset] = [
        .image: ToolPreset(toolId: "image.compress", values: ["format": "jpeg", "quality": "72"]),
        .raw: ToolPreset(toolId: "image.convert", values: ["format": "jpeg", "quality": "90"]),
        .video: ToolPreset(toolId: "video.compress", values: ["codec": "h264", "quality": "balanced", "height": "1080"]),
        .pdf: ToolPreset(toolId: "pdf.compress", values: ["level": "medium"]),
    ]

    @ObservationIgnored private let defaults: UserDefaults
    /// While `reload()` reads the store back, nothing is written (a reset stays a reset).
    @ObservationIgnored private var loading = false

    /// Modifiers on the droplet pick an action (off: every drop is the default routing).
    var instantEnabled: Bool { didSet { if !loading { defaults.set(instantEnabled, forKey: Key.instantEnabled) } } }
    private(set) var modifierActions: [ActionModifier: IrisActionSpec] = [:]
    private(set) var convertDefaults: [ToolFileKind: ToolPreset] = [:]
    /// The global pause: no rule runs (files that arrive meanwhile are skipped).
    var automationPaused: Bool { didSet { if !loading { defaults.set(automationPaused, forKey: Key.automationPaused) } } }
    /// Watched-folder rules (AutomationEngine edits them; Settings reads them through it).
    var rules: [WatchRule] { didSet { if !loading { Self.store(rules, Key.rules, in: defaults) } } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [Key.instantEnabled: true, Key.automationPaused: false])
        instantEnabled = defaults.bool(forKey: Key.instantEnabled)
        automationPaused = defaults.bool(forKey: Key.automationPaused)
        rules = Self.load([WatchRule].self, Key.rules, from: defaults) ?? []
        loadMappings()
    }

    /// Reads every value back from the store (after Settings › Reset or Import).
    func reload() {
        loading = true
        defer { loading = false }
        instantEnabled = defaults.bool(forKey: Key.instantEnabled)
        automationPaused = defaults.bool(forKey: Key.automationPaused)
        rules = Self.load([WatchRule].self, Key.rules, from: defaults) ?? []
        loadMappings()
    }

    private func loadMappings() {
        for m in ActionModifier.allCases {
            modifierActions[m] = Self.load(IrisActionSpec.self, Key.modifier(m), from: defaults) ?? Self.defaultModifierActions[m] ?? .none
        }
        convertDefaults = [:]
        for k in ToolFileKind.allCases {
            if let p = Self.load(ToolPreset.self, Key.convert(k), from: defaults) ?? Self.defaultConvert[k], ToolRegistry.tool(p.toolId) != nil {
                convertDefaults[k] = p
            }
        }
    }

    /// Back to the built-in convert presets (Settings › Drop & Actions).
    func resetConvertPresets() {
        for k in ToolFileKind.allCases { defaults.removeObject(forKey: Key.convert(k)) }
        loadMappings()
    }

    // MARK: Modifier → action

    func action(for m: ActionModifier) -> IrisActionSpec { modifierActions[m] ?? .none }

    func setAction(_ spec: IrisActionSpec, for m: ActionModifier) {
        modifierActions[m] = spec
        Self.store(spec, Key.modifier(m), in: defaults)
    }

    /// The action for the modifiers held at drop time; nil = the default routing (I-28).
    func instantAction(for flags: NSEvent.ModifierFlags) -> IrisActionSpec? {
        guard instantEnabled, let m = ActionModifier.held(flags) else { return nil }
        let spec = action(for: m)
        return spec.isNone ? nil : spec
    }

    func resetModifierActions() {
        for m in ActionModifier.allCases {
            defaults.removeObject(forKey: Key.modifier(m))
            modifierActions[m] = Self.defaultModifierActions[m] ?? .none
        }
    }

    // MARK: Convert defaults

    func convertPreset(for kind: ToolFileKind) -> ToolPreset? { convertDefaults[kind] }

    /// nil = this kind isn't converted.
    func setConvertPreset(_ p: ToolPreset?, for kind: ToolFileKind) {
        convertDefaults[kind] = p
        if let p { Self.store(p, Key.convert(kind), in: defaults) }
        // "None" must survive the registered default: store an empty tool id.
        else { Self.store(ToolPreset(toolId: ""), Key.convert(kind), in: defaults) }
    }

    /// The choices a picker offers for a modifier or a rule (Settings › Actions).
    static var actionChoices: [IrisActionSpec] {
        [.none, .shelf, .convert, .airdrop] + ToolRegistry.all.map { .tool($0.id) }
    }

    /// A spec's title for what's being dragged: Convert names the tool when the drag is
    /// one kind ("Compress image", "Compress video").
    func title(of spec: IrisActionSpec, dragKinds: Set<DragKind>) -> String {
        guard spec.kind == .convert else { return spec.title }
        let kinds = Set(dragKinds.compactMap(Self.toolKind))
        if kinds.count == 1, let k = kinds.first, let t = convertDefaults[k]?.tool { return t.title }
        return spec.title
    }

    nonisolated static func toolKind(_ d: DragKind) -> ToolFileKind? {
        switch d {
        case .image: .image
        case .raw: .raw
        case .video: .video
        case .pdf: .pdf
        case .folder: .folder
        default: nil
        }
    }

    // MARK: JSON in UserDefaults

    private static func load<T: Decodable>(_ type: T.Type, _ key: String, from d: UserDefaults) -> T? {
        guard let s = d.string(forKey: key), let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder.iris.decode(T.self, from: data)
    }

    private static func store<T: Encodable>(_ value: T, _ key: String, in d: UserDefaults) {
        guard let data = try? JSONEncoder.iris.encode(value), let s = String(data: data, encoding: .utf8) else { return }
        d.set(s, forKey: key)
    }
}
