import AppKit
import ApplicationServices

/// Does macOS describe its own island to Accessibility? Writes what MenuBarAgent
/// (and the element under the camera) report to ~/Library/Logs/iris-ax.log, at
/// launch and every time the island opens. Diagnostic only (2026-12-06).
@MainActor
enum AXProbe {
    static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/iris-ax.log")
    private static var prompted = false

    static func run(reason: String, islandCenter: NSPoint?) {
        var out = "\n==== \(Date.now.formatted(.iso8601)) \(reason)\n"
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: !prompted] as CFDictionary
        prompted = true
        guard AXIsProcessTrustedWithOptions(options) else {
            append(out + "not trusted (System Settings > Privacy & Security > Accessibility > Iris)\n")
            return
        }
        for id in ["com.apple.MenuBarAgent", "com.apple.systemuiserver", "com.apple.controlcenter"] {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                out += "-- \(id) pid \(app.processIdentifier)\n"
                var budget = 600
                dump(AXUIElementCreateApplication(app.processIdentifier), depth: 0, budget: &budget, into: &out)
            }
        }
        if let c = islandCenter, let screen = NSScreen.islandScreen {
            // AX uses top-left origin.
            let y = Float(screen.frame.maxY - c.y)
            var hit: AXUIElement?
            let err = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(c.x), y, &hit)
            out += "-- element at island center (\(Int(c.x)), \(Int(y))): err \(err.rawValue)\n"
            var el = hit
            var hops = 0
            while let e = el, hops < 8 {
                out += "  " + describe(e) + "\n"
                var parent: CFTypeRef?
                el = AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent) == .success ? (parent as! AXUIElement) : nil
                hops += 1
            }
        }
        append(out)
    }

    private static func dump(_ el: AXUIElement, depth: Int, budget: inout Int, into out: inout String) {
        guard budget > 0, depth < 9 else { return }
        budget -= 1
        out += String(repeating: "  ", count: depth) + describe(el) + "\n"
        var kids: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success,
              let children = kids as? [AXUIElement] else { return }
        for child in children { dump(child, depth: depth + 1, budget: &budget, into: &out) }
    }

    private static func describe(_ el: AXUIElement) -> String {
        func str(_ attr: String) -> String? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v else { return nil }
            if let s = v as? String { return s.isEmpty ? nil : s }
            if CFGetTypeID(v) == AXValueGetTypeID() {
                let ax = v as! AXValue
                var p = CGPoint.zero, s = CGSize.zero
                if AXValueGetValue(ax, .cgPoint, &p) { return "(\(Int(p.x)),\(Int(p.y)))" }
                if AXValueGetValue(ax, .cgSize, &s) { return "\(Int(s.width))x\(Int(s.height))" }
            }
            return "\(v)"
        }
        var parts: [String] = []
        for (label, attr) in [("role", kAXRoleAttribute), ("sub", kAXSubroleAttribute), ("title", kAXTitleAttribute),
                              ("desc", kAXDescriptionAttribute), ("id", "AXIdentifier"), ("value", kAXValueAttribute),
                              ("pos", kAXPositionAttribute), ("size", kAXSizeAttribute)] as [(String, String)] {
            if let v = str(attr) { parts.append("\(label)=\(v.prefix(80))") }
        }
        var names: CFArray?
        if AXUIElementCopyAttributeNames(el, &names) == .success, let n = names as? [String] {
            let extra = n.filter { !["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXIdentifier", "AXValue", "AXPosition",
                                     "AXSize", "AXChildren", "AXParent", "AXTopLevelUIElement", "AXWindow", "AXFocused",
                                     "AXEnabled", "AXRoleDescription", "AXFrame", "AXHelp"].contains($0) }
            if !extra.isEmpty { parts.append("attrs=\(extra.joined(separator: ","))") }
        }
        return parts.joined(separator: " ")
    }

    private static func append(_ text: String) {
        let data = Data(text.utf8)
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: logURL)
        }
    }
}
