import AppKit
import PDFKit
import SwiftUI

/// Native interactions in one isolated app process, including SwiftUI sheets and popovers.
@MainActor
private struct TutorialDriver {
    let window: NSWindow
    let view: NSView
    let originalPlot: PlotView
    let screenshots: URL

    func settle() {
        let until = Date().addingTimeInterval(0.23)
        while Date() < until {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        for surface in surfaces {
            surface.layoutSubtreeIfNeeded()
            surface.window?.displayIfNeeded()
        }
    }

    private var surfaces: [NSView] {
        var candidates = [window.attachedSheet, NSApp.keyWindow].compactMap { $0 }
        candidates += NSApp.windows.filter { $0 !== window && $0.isVisible }
        candidates.append(window)
        var seen = Set<ObjectIdentifier>()
        return candidates.compactMap { win in
            guard seen.insert(ObjectIdentifier(win)).inserted else { return nil }
            return win.contentView
        }
    }

    private func elements(_ node: AnyObject) -> [AnyObject] {
        [node] + (node.accessibilityChildren?() ?? []).flatMap { elements($0 as AnyObject) }
    }

    func find(_ name: String, roles: [NSAccessibility.Role] = []) throws -> (AnyObject, NSView) {
        var labels = [String]()
        for surface in surfaces {
            guard let win = surface.window else { continue }
            _ = surface.accessibilityHitTest(win.convertPoint(toScreen: .zero))
            for node in elements(surface) {
                let id = node.accessibilityIdentifier?() ?? ""
                let label = node.accessibilityLabel?() ?? ""
                let title = node.accessibilityTitle?() ?? ""
                if !id.isEmpty || !label.isEmpty { labels.append("\(id)/\(label)") }
                guard [id, label, title].contains(name),
                      roles.isEmpty || roles.contains(node.accessibilityRole?() ?? .unknown) else { continue }
                return (node, surface)
            }
        }
        throw NMRError("Missing tutorial control ‘\(name)’. Rendered controls: \(labels.joined(separator: ", "))")
    }

    func enabled(_ name: String) throws -> Bool { try find(name).0.isAccessibilityEnabled?() == true }

    func press(_ name: String) throws {
        let (node, _) = try find(name, roles: [.button, .checkBox, .radioButton, .popUpButton, .menuItem])
        try insist(node.isAccessibilityEnabled?() == true && node.accessibilityPerformPress?() == true,
                   "Control ‘\(name)’ did not respond")
        settle()
    }

    func enter(_ value: String, into name: String) throws {
        let (node, surface) = try find(name, roles: [.textField])
        guard let win = surface.window, let frame = node.accessibilityFrame?() else {
            throw NMRError("Missing text field coordinates: " + name)
        }
        let point = win.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        let hit = surface.hitTest(surface.superview?.convert(point, from: nil) ?? point)
        // An already active field can return the native field editor in hit testing.
        if let field = hit as? NSTextField { win.makeFirstResponder(field) }
        guard let editor = win.firstResponder as? NSTextView,
              editor.isFieldEditor, hit is NSTextField || hit === editor else {
            throw NMRError("Spotlight intercepted the native field ‘\(name)’: \(String(describing: hit))")
        }
        editor.selectAll(nil)
        editor.insertText(value, replacementRange: editor.selectedRange())
        settle()
    }

    func check(_ tutorial: StudioTutorial, _ expected: StudioTutorial.Step) throws {
        try insist(tutorial.step == expected, "Expected \(expected), got \(String(describing: tutorial.step))")
        let (heading, root) = try find("tutorial.step.title")
        let (exit, _) = try find("tutorial.exit")
        guard let win = root.window else { throw NMRError("Detached tutorial step") }
        let onScreen = win.convertToScreen(root.convert(root.bounds, to: nil))
        for node in [heading, exit] {
            guard let frame = node.accessibilityFrame?() else { throw NMRError("Missing card frame for \(expected)") }
            try insist(!frame.isEmpty && onScreen.insetBy(dx: -1, dy: -1).contains(frame),
                       "Tutorial card clipped at \(expected)")
        }
        guard let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { throw NMRError("Tutorial bitmap") }
        root.cacheDisplay(in: root.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw NMRError("Tutorial PNG") }
        try png.write(to: screenshots.deletingPathExtension().appendingPathExtension("\(tutorial.stepNumber).png"))
    }

    private func plotAndState() throws -> (PlotView, PlotState) {
        guard let plot = allPlots(view).first(where: { $0 !== originalPlot }), let state = plot.state else {
            throw NMRError("Missing practice plot")
        }
        return (plot, state)
    }

    private func mouse(_ kind: NSEvent.EventType, plot: PlotView, point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: kind, location: plot.convert(point, to: nil), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    func pickReference() throws {
        let (plot, state) = try plotAndState()
        let spectrum = state.spectrum
        let candidates = spectrum.ppm.indices.filter { (7.28...7.32).contains(spectrum.ppm[$0]) }
        guard let index = candidates.max(by: { spectrum.real[$0] < spectrum.real[$1] }) else {
            throw NMRError("Missing simulated CDCl₃ peak")
        }
        let geometry = PlotGeometry(field: plot.field, ordinate: state.ordinateSpan)
        let point = CGPoint(x: geometry.x(spectrum.ppm[index], in: state.window), y: geometry.y(spectrum.real[index]))
        guard let pad = view.hitTest(plot.convert(point, to: view.superview)), pad !== plot else {
            throw NMRError("Reference picker failed hit testing")
        }
        pad.mouseDown(with: mouse(.leftMouseDown, plot: plot, point: point))
        pad.mouseUp(with: mouse(.leftMouseUp, plot: plot, point: point))
        settle()
    }

    func drag(_ high: Double, _ low: Double, peakBox: Bool = false) throws {
        let (plot, state) = try plotAndState()
        let geometry = PlotGeometry(field: plot.field, ordinate: state.ordinateSpan)
        let a = CGPoint(x: geometry.x(high, in: state.window),
                        y: peakBox ? plot.field.maxY - 2 : plot.field.midY)
        let b = CGPoint(x: geometry.x(low, in: state.window),
                        y: peakBox ? plot.field.minY + 2 : plot.field.midY)
        try insist(view.hitTest(plot.convert(a, to: view.superview)) === plot,
                   "Spotlight intercepted a native spectrum drag at \(high) ppm")
        plot.mouseDown(with: mouse(.leftMouseDown, plot: plot, point: a))
        plot.mouseDragged(with: mouse(.leftMouseDragged, plot: plot, point: b))
        plot.mouseUp(with: mouse(.leftMouseUp, plot: plot, point: b))
        settle()
    }
}

private func insist(_ condition: Bool, _ message: String) throws {
    if !condition { throw NMRError("Tutorial check failed: " + message) }
}

@MainActor
private func allPlots(_ node: NSView) -> [PlotView] {
    (node as? PlotView).map { [$0] } ?? node.subviews.flatMap(allPlots)
}

@MainActor
enum TutorialUICheck {
    static func run(w: Workbench, window: NSWindow, destination: URL) throws {
        NSApp.finishLaunching()
        let size = window.contentLayoutRect.size
        let outputDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outputDirectory) }
        w.window = 1.0...4.5
        let originalWindow = w.window, originalDocument = w.documentRevision
        let originalHistory = w.journal.history.count, originalSignal = w.spectrum.real
        let originalMarks = w.marks, originalSelection = w.selectedIntegralID, originalDirty = w.dirty
        let session = StudioTutorialSession(outputDirectory: outputDirectory)
        let view = NSHostingView(rootView: StudioView(w: w, initialTool: .integral, session: session))
        view.frame = CGRect(origin: .zero, size: size)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        // AppKit only presents popovers for ordered windows. Keep the host
        // transparent and behind the user's work; capture views offscreen.
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        var role: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXRoleAttribute as CFString, &role)
        view.layoutSubtreeIfNeeded()
        guard let originalPlot = allPlots(view).first else { throw NMRError("Missing original plot") }
        let ui = TutorialDriver(window: window, view: view, originalPlot: originalPlot, screenshots: destination)
        ui.settle()
        try ui.press("新手教学")
        guard let practice = session.practice else { throw NMRError("Tutorial button failed") }
        let tutorial = practice.tutorial, demo = practice.workbench
        func check(_ expected: StudioTutorial.Step) throws { try ui.check(tutorial, expected) }
        try check(.openPractice)
        try ui.press("打开")
        try ui.press("tutorial.fixture")
        let timeout = Date().addingTimeInterval(45)
        while tutorial.step == .openPractice && Date() < timeout && demo.error == nil { ui.settle() }
        try check(.chooseReference)
        try ui.press("溶剂参考")
        try check(.selectSolvent)
        try ui.press("参考溶剂")
        try ui.press("reference.solvent.s:cdcl3")
        try check(.pickReference)
        try ui.pickReference()
        try check(.applyReference)
        try ui.press("reference.apply")
        try check(.zoom)
        try insist(demo.referenceEdit?.target.solventID == "cdcl3" && abs(demo.applied.offset + 0.04) < 0.003,
                   "Calibration did not correct the practice spectrum")
        let originalDemoRange = demo.window
        try ui.drag(1.63, 1.51)
        try insist(tutorial.step == .zoom && demo.window == originalDemoRange, "Missed zoom changed the viewport")
        try ui.drag(2.6, 1.5)
        try check(.chooseIntegral)
        try ui.press("积分")
        try check(.integrate)
        try ui.drag(2.15, 2.10)
        try insist(tutorial.step == .integrate && demo.marks.isEmpty, "Off-peak drag created an integral")
        try ui.drag(2.15, 1.95)
        try check(.editBoundary)
        guard let integral = demo.marks.first else { throw NMRError("Missing new integral") }
        let oldBounds = demo.bounds(integral)
        try ui.enter("abc", into: "左边界（高 ppm）")
        try insist(try !ui.enabled("应用边界") && demo.bounds(demo.marks[0]) == oldBounds && tutorial.step == .editBoundary,
                   "Invalid typing committed an edit")
        try ui.enter(String(format: "%.2f", locale: Locale.current, tutorial.requestedLeft), into: "左边界（高 ppm）")
        try insist(demo.bounds(demo.marks[0]) == oldBounds && tutorial.step == .editBoundary,
                   "Typing advanced without an explicit commit")
        try ui.press("应用边界")
        try check(.configureIntegral)
        try insist(demo.bounds(demo.marks[0]).lowerBound == oldBounds.lowerBound &&
                   abs(demo.bounds(demo.marks[0]).upperBound - tutorial.requestedLeft) < 0.000001,
                   "Committed result disagrees with entered range")
        try ui.press("tutorial.referenceSettings")
        try check(.setHydrogens)
        try ui.press("取消")
        try check(.configureIntegral)
        try ui.press("tutorial.referenceSettings")
        try ui.press("将本积分设为定量参照")
        try ui.enter("3", into: "参照积分的参考值")
        try ui.press("保存")
        try insist(demo.reference?.markID == integral.id && demo.relativeArea(demo.marks[0]) == 3, "Normalization")
        for (index, signal) in [(2.05, 3), (4.12, 2), (1.26, 3)].enumerated() {
            let (center, hydrogens) = signal
            if index > 0 {
                try check(.restoreFull)
                try ui.press("全谱")
                try check(.zoom)
                guard let zoom = tutorial.guide else { throw NMRError("Missing zoom guide") }
                try ui.drag(zoom.upperBound, zoom.lowerBound)
                try check(.chooseIntegral)
                try ui.press("积分")
                try check(.integrate)
                guard let region = tutorial.guide else { throw NMRError("Missing integral guide") }
                try ui.drag(region.upperBound, region.lowerBound)
            }
            try check(.choosePeaks)
            try ui.press("标峰")
            try check(.markPeak)
            try ui.drag(center + 0.07, center - 0.07, peakBox: true)
            try check(.reviewPeaks)
            try ui.press("tutorial.reviewPeaks")
            try check(.assignPeak)
            try ui.press("tutorial.linkIntegral")
            try ui.enter(String(hydrogens), into: "赋氢数")
            try ui.press("tutorial.confirmPeak")
        }
        try check(.openReport)
        try ui.press("专业 TXT")
        try check(.exportText)
        try ui.press("tutorial.writeTXT")
        try check(.saveProject)
        try ui.press("保存")
        try check(.exportCSV)
        try ui.press("导出")
        try ui.press("全谱 CSV…")
        try check(.fullForPDF)
        try ui.press("全谱")
        try check(.exportPDF)
        try ui.press("导出")
        try ui.press("矢量 PDF…")
        try check(.exportPNG)
        try ui.press("导出")
        try ui.press("PNG · 1200 px…")
        try check(.complete)
        try verifyFiles(tutorial.outputs, against: demo)
        let artifacts = destination.deletingLastPathComponent()
            .appendingPathComponent(destination.deletingPathExtension().lastPathComponent + "-files", isDirectory: true)
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        for url in tutorial.outputs {
            try Data(contentsOf: url).write(to: artifacts.appendingPathComponent(url.lastPathComponent), options: .atomic)
        }
        try ui.press("完成教学")
        try insist(session.practice == nil, "Completion did not dismiss")
        try ui.press("新手教学")
        try insist(session.practice?.tutorial.step == .openPractice && session.practice?.workbench.marks.isEmpty == true,
                   "Replay did not start clean")
        try ui.press("退出教学")
        try insist(session.practice == nil && originalPlot.tool == .integral && originalPlot.state?.bands.count == originalMarks.count &&
                   w.window == originalWindow && w.documentRevision == originalDocument && w.spectrum.real == originalSignal &&
                   w.selectedIntegralID == originalSelection && w.reference?.markID == originalSelection &&
                   w.journal.history.count == originalHistory && w.dirty == originalDirty &&
                   w.marks.elementsEqual(originalMarks, by: { $0.id == $1.id && $0.lo == $1.lo && $0.hi == $1.hi }),
                   "Original editor lost document, selection, history, tool, view or unsaved measurements")
        print("PASS full tutorial, calibrated shift, three assigned peak groups, TXT/project/CSV/PDF/PNG readback, replay and exit at \(Int(size.width))×\(Int(size.height))")
    }

    private static func verifyFiles(_ outputs: [URL], against demo: Workbench) throws {
        try insist(outputs.map(\.pathExtension) == ["txt", "nmrstudio", "csv", "pdf", "png"], "Missing artifact: \(outputs)")
        let text = try String(contentsOf: outputs[0], encoding: .utf8)
        try insist(text.contains("¹H NMR") && text.contains("400 MHz") && text.contains("CDCl₃") && text.contains("2.05 (s, 3H)") &&
                   text.contains("4.12 (q,") && text.contains("2H)") && text.contains("1.26 (t,"),
                   "TXT did not report measured shift, multiplicity and hydrogen assignment: \(text)")
        let reopened = Workbench()
        reopened.load(outputs[1])
        let timeout = Date().addingTimeInterval(45)
        while reopened.busy && Date() < timeout {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        let persisted = try StudioProject.load(from: outputs[1])
        guard !reopened.busy, reopened.error == nil, let marks = persisted.peaks?.groups, let report = reopened.textReport else {
            throw NMRError("Cannot reopen annotated project")
        }
        try insist(reopened.referenceEdit?.id == demo.referenceEdit?.id && reopened.applied.offset == demo.applied.offset &&
                   reopened.reference?.markID == demo.reference?.markID && reopened.marks.count == 3 && marks.count == 3,
                   "Reopened project lost calibration, integrals or peaks")
        try insist(NMRTextReport.preview(report).exportText == text, "Saved report disagrees with exported TXT")
        let signals: [(Double, Int, NativeNMRPeakMultiplicity)] = [(2.05, 3, .s), (4.12, 2, .q), (1.26, 3, .t)]
        for (center, hydrogens, multiplicity) in signals {
            guard let mark = reopened.marks.first(where: { reopened.bounds($0).contains(center) }),
                  let area = reopened.relativeArea(mark),
                  let group = marks.first(where: { $0.linkedMarkID == mark.id.uuidString }) else {
                throw NMRError("Reopened project lost measurement link at \(center) ppm")
            }
            try insist(abs(area - Double(hydrogens)) < 0.15 && group.included &&
                       group.approval?.multiplicity == multiplicity && group.assignedH == hydrogens,
                       "Reopened measurement mismatch at \(center) ppm: \(area), \(group)")
        }
        guard case let .spectrum(csv) = try Reader.open(outputs[2]).input else { throw NMRError("Invalid spectrum CSV") }
        try insist(csv.ppm == demo.spectrum.ppm && csv.real == demo.spectrum.real,
                   "CSV did not round-trip the calibrated full spectrum")
        try insist(demo.window == demo.spectrum.range, "PDF export used a cropped viewport")
        guard let pdf = PDFDocument(url: outputs[3]) else { throw NMRError("Invalid PDF") }
        guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: outputs[4])) else { throw NMRError("Invalid PNG") }
        try insist(bitmap.pixelsWide == 1200 && bitmap.pixelsHigh > 0, "Wrong PNG dimensions")
        try insist(pdf.pageCount == 1 && pdf.string?.contains("ppm") == true, "PDF did not contain the plotted shift axis")
    }
}
