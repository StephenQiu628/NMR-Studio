import AppKit
import SwiftUI

// Compile with Sources/*.swift except Studio.swift; this file supplies @main.
// Exercises the production SwiftUI views through native accessibility actions.
@MainActor
private struct SolventUIDriver {
    let window: NSWindow

    private var surfaces: [NSView] {
        var seen = Set<ObjectIdentifier>()
        let windows = [window.attachedSheet, NSApp.keyWindow].compactMap { $0 }
            + NSApp.windows.filter { $0 !== window && $0.isVisible } + [window]
        return windows.compactMap { win in
            guard seen.insert(ObjectIdentifier(win)).inserted else { return nil }
            return win.contentView
        }
    }

    func settle() {
        let until = Date().addingTimeInterval(0.25)
        while Date() < until {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        for surface in surfaces {
            surface.layoutSubtreeIfNeeded()
            surface.window?.displayIfNeeded()
        }
    }

    private func elements(_ node: AnyObject) -> [AnyObject] {
        [node] + (node.accessibilityChildren?() ?? []).flatMap { elements($0 as AnyObject) }
    }

    private func nodes() -> [(AnyObject, NSView)] {
        surfaces.flatMap { surface in
            if let win = surface.window {
                _ = surface.accessibilityHitTest(win.convertPoint(toScreen: .zero))
            }
            return elements(surface).map { ($0, surface) }
        }
    }

    func find(_ name: String, roles: [NSAccessibility.Role] = []) throws -> (AnyObject, NSView) {
        let all = nodes()
        if let found = all.first(where: { node, _ in
            let names = [node.accessibilityIdentifier?() ?? "", node.accessibilityLabel?() ?? "",
                         node.accessibilityTitle?() ?? ""]
            return names.contains(name) && (roles.isEmpty || roles.contains(node.accessibilityRole?() ?? .unknown))
        }) { return found }
        let names = all.compactMap { node, _ -> String? in
            let name = node.accessibilityIdentifier?() ?? node.accessibilityLabel?() ?? node.accessibilityTitle?() ?? ""
            return name.isEmpty ? nil : name
        }
        throw NMRError("Solvent UI missing ‘\(name)’; available: \(names.joined(separator: ", "))")
    }

    func press(_ name: String) throws {
        let (node, _) = try find(name, roles: [.button, .checkBox, .radioButton, .popUpButton, .menuItem])
        try check(node.isAccessibilityEnabled?() == true && node.accessibilityPerformPress?() == true,
                  "Control did not respond: " + name)
        settle()
    }

    func enter(_ value: String, into name: String) throws {
        // Some ordinary SwiftUI TextFields expose their placeholder only on
        // the native NSTextField, with no matching accessibility label.
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        if let field = surfaces.flatMap(fields).first(where: { $0.placeholderString == name }),
           let win = field.window {
            win.makeFirstResponder(field)
            guard let editor = win.firstResponder as? NSTextView, editor.isFieldEditor else {
                throw NMRError("Cannot focus native field: " + name)
            }
            editor.selectAll(nil)
            editor.insertText(value, replacementRange: editor.selectedRange())
            settle()
            return
        }
        let (node, surface) = try find(name, roles: [.textField])
        guard let win = surface.window, let frame = node.accessibilityFrame?() else {
            throw NMRError("Missing field coordinates: " + name)
        }
        let point = win.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        let hit = surface.hitTest(surface.superview?.convert(point, from: nil) ?? point)
        if let field = hit as? NSTextField { win.makeFirstResponder(field) }
        guard let editor = win.firstResponder as? NSTextView, editor.isFieldEditor,
              hit is NSTextField || hit === editor else {
            throw NMRError("Cannot enter native field: \(name); hit \(String(describing: hit))")
        }
        editor.selectAll(nil)
        editor.insertText(value, replacementRange: editor.selectedRange())
        settle()
    }

    func value(_ name: String, role: NSAccessibility.Role = .button) throws -> String {
        let (node, _) = try find(name, roles: [role])
        let selector = NSSelectorFromString("accessibilityValue")
        guard let element = node as? NSObject, element.responds(to: selector) else {
            throw NMRError("Control does not expose accessibilityValue: " + name)
        }
        return element.perform(selector)?.takeUnretainedValue() as? String ?? ""
    }

    func options(prefix: String) -> Set<String> {
        Set(nodes().compactMap { node, _ in
            guard node.accessibilityRole?() == .button,
                  let id = node.accessibilityIdentifier?(), id.hasPrefix(prefix) else { return nil }
            return String(id.dropFirst(prefix.count))
        })
    }

    func capture(containing name: String, to url: URL) throws {
        let (_, surface) = try find(name)
        guard let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else {
            throw NMRError("Cannot render solvent UI")
        }
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NMRError("Cannot encode solvent UI")
        }
        try png.write(to: url)
    }
}

private func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw NMRError("Solvent UI check failed: " + message) }
}

@main
@MainActor
struct SolventUICheck {
    static func main() throws {
        let args = CommandLine.arguments
        func argument(_ key: String, default fallback: String) -> String {
            guard let index = args.firstIndex(of: key), index + 1 < args.count else { return fallback }
            return args[index + 1]
        }
        let theme = argument("--theme", default: "light")
        let output = URL(fileURLWithPath: argument("--output", default: "/tmp/nmr-solvent-ui"), isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        UserDefaults.standard.setVolatileDomain(["NMRStudio.appearance": theme], forName: UserDefaults.argumentDomain)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
        window.alphaValue = 0
        defer { window.orderOut(nil); window.contentView = nil }
        let ui = SolventUIDriver(window: window)
        func host<V: View>(_ root: V) {
            let view = NSHostingView(rootView: root)
            view.frame = CGRect(origin: .zero, size: window.contentLayoutRect.size)
            view.autoresizingMask = [.width, .height]
            window.contentView = view
            window.orderBack(nil)
            var role: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXRoleAttribute as CFString, &role)
            ui.settle()
        }

        let w = Workbench()
        let deadline = Date().addingTimeInterval(30)
        while w.busy && Date() < deadline { ui.settle() }
        try check(!w.busy && w.error == nil, "Demo load")
        let history = w.journal.history.count, offset = w.applied.offset
        let document = w.documentRevision, signal = w.spectrum.real
        let session = StudioTutorialSession()
        host(StudioView(w: w, initialTool: .solventReference, session: session))
        try ui.press("参考溶剂")
        let expected = Set(StudioReferences.targets.filter { $0.nucleusKey == "1H" }.compactMap(\.solventID))
        try check(ui.options(prefix: "reference.solvent.s:") == expected, "Full proton solvent menu")
        for query in ["三氟乙醇", "TFE"] {
            try ui.enter(query, into: "reference.solvent.search")
            try check(ui.options(prefix: "reference.solvent.s:") == ["tfe-d3"], "TFE query: " + query)
        }
        guard let hfip = StudioReferences.solventID("HFIP") else { throw NMRError("HFIP is missing from the catalog") }
        try ui.enter("HFIP", into: "reference.solvent.search")
        try check(ui.options(prefix: "reference.solvent.s:").contains(hfip), "HFIP result")
        try ui.capture(containing: "reference.solvent.search", to: output.appendingPathComponent("reference-hfip.png"))
        try ui.enter("不存在的溶剂xyz", into: "reference.solvent.search")
        try check(ui.options(prefix: "reference.solvent.s:").isEmpty, "Empty search results")
        try ui.enter("TFE", into: "reference.solvent.search")
        try ui.press("reference.solvent.s:tfe-d3")
        guard let line = StudioReferences.targets.first(where: { $0.id == "tfe-d3.proton.ch2" }) else {
            throw NMRError("Missing persistent TFE methylene site")
        }
        let siteLabel = "\(line.material) · \(line.site) · \(String(line.ppm)) ppm"
        try ui.press("参考位点")
        try ui.press(siteLabel)
        let selectedSolvent = try ui.value("参考溶剂"), selectedSite = try ui.value("参考位点")
        try check(selectedSolvent == StudioReferences.choiceName(solventID: "tfe-d3") && selectedSite == siteLabel,
                  "Selected TFE solvent and site")
        try ui.press("参考溶剂")
        try ui.enter("不存在的溶剂xyz", into: "reference.solvent.search")
        try check(try ui.value("参考溶剂") == selectedSolvent && ui.value("参考位点") == selectedSite,
                  "Filtering cleared the selected solvent or site")
        try ui.enter("TFE", into: "reference.solvent.search")
        try ui.press("reference.solvent.s:tfe-d3")
        try check(try ui.value("参考位点") == selectedSite, "Reselecting the same solvent cleared the site")
        try ui.capture(containing: "参考位点", to: output.appendingPathComponent("reference-selected.png"))
        print("PASS native reference menu: \(expected.count) proton solvents; Chinese/TFE/HFIP/empty search; selected site retained")
        fflush(stdout)

        // Start the real tutorial and use its ordinary controls, including a wrong choice.
        try ui.press("新手教学")
        guard let practice = session.practice else { throw NMRError("Tutorial did not start") }
        try ui.press("打开")
        try ui.press("tutorial.fixture")
        let tutorialDeadline = Date().addingTimeInterval(45)
        while practice.tutorial.step == .openPractice && Date() < tutorialDeadline && practice.workbench.error == nil { ui.settle() }
        try check(practice.tutorial.step == .chooseReference, "Tutorial fixture")
        try ui.press("溶剂参考")
        try ui.press("参考溶剂")
        try ui.enter("TFE", into: "reference.solvent.search")
        try ui.press("reference.solvent.s:tfe-d3")
        try check(practice.tutorial.step == .selectSolvent, "Wrong solvent advanced the tutorial")
        try ui.press("参考溶剂")
        try ui.enter("不存在的溶剂xyz", into: "reference.solvent.search")
        try check(practice.tutorial.step == .selectSolvent, "Searching changed the tutorial step")
        try ui.enter("氯仿", into: "reference.solvent.search")
        try ui.press("reference.solvent.s:cdcl3")
        try check(practice.tutorial.step == .pickReference, "Correct solvent did not advance tutorial")
        try ui.press("退出教学")
        try check(session.practice == nil && w.documentRevision == document && w.journal.history.count == history
                  && w.applied.offset == offset && w.spectrum.real == signal,
                  "Solvent searches or tutorial changed the live spectrum")
        print("PASS native tutorial solvent search: wrong choice blocked, correct choice advances, live spectrum unchanged")
        fflush(stdout)

        // Use the real report sheet and inspect its existing save callback.
        var saved: NMRReportDraft?
        let spectrum = NMRSpectrum(id: UUID(), sampleID: nil, nucleus: .proton, selected: true,
                                   observedMHz: 400, solventDisplayName: "CDCl₃")
        host(NMRTextExportSheet(report: NMRReportDraft(spectra: [spectrum]), save: { saved = $0 }).studioTheme())
        try ui.press("选择溶剂…")
        try ui.enter("三氟乙醇", into: "report.solvent.search")
        try check(ui.options(prefix: "report.solvent.") == ["tfe-d3"], "Report Chinese search")
        try ui.press("report.solvent.tfe-d3")
        try ui.press("保存草稿到工程")
        try check(saved?.spectra.first?.solventDisplayName == "TFE-d₃", "Report wrote the long display label")
        try ui.press("选择溶剂…")
        try ui.enter("HFIP", into: "report.solvent.search")
        try check(ui.options(prefix: "report.solvent.").contains(hfip), "Report HFIP search")
        try ui.capture(containing: "report.solvent.search", to: output.appendingPathComponent("report-hfip.png"))
        try ui.press("report.solvent." + hfip)
        try ui.press("保存草稿到工程")
        try check(saved?.spectra.first?.solventDisplayName == StudioReferences.solventName("HFIP"), "Report HFIP short name")
        try ui.press("选择溶剂…")
        try ui.enter("不存在的溶剂xyz", into: "report.solvent.search")
        try check(ui.options(prefix: "report.solvent.").isEmpty, "Report empty results")
        try ui.press("自定义 / 输入混合溶剂…")
        try ui.enter("TFE / D₂O", into: "实际溶剂（也可直接输入）")
        try ui.press("保存草稿到工程")
        try check(saved?.spectra.first?.solventDisplayName == "TFE / D₂O", "Report custom mixture")
        try ui.press("选择溶剂…")
        try ui.press("清除")
        try ui.press("保存草稿到工程")
        try check(saved?.spectra.first?.solventDisplayName == nil, "Report clear")
        print("PASS native report menu: Chinese/HFIP/empty search, short names, custom mixture, clear; \(theme) screenshots at \(output.path)")
    }
}
