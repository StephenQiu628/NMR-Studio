import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct Mark: Identifiable, Codable {
    var id = UUID()
    let lo, hi: Double // Stored on the original reference scale.
    var isPeak: Bool { lo == hi }
}

enum StackDisplayMode: String, CaseIterable, Identifiable {
    case stacked = "堆叠"
    case overlay = "重叠"
    var id: Self { self }
}

struct OverlaySpectrum: Identifiable {
    let id: UUID
    var name: String
    var format: String
    var spectrum: Spectrum
    var colorHex: UInt32
    var visible: Bool = true
    var scale: Double = 1.0

    static let palette: [UInt32] = [
        0xF59E0B, // 琥珀橙
        0xEC4899, // 玫红
        0x8B5CF6, // 紫罗兰
        0x10B981, // 翡翠绿
        0x3B82F6, // 天蓝
        0xEF4444  // 珊瑚红
    ]
}
@MainActor final class Workbench: ObservableObject {
    @Published var dataset = Dataset.demo
    @Published var spectrum: Spectrum {
        didSet { integralInteractionRevision = UUID() }
    }
    @Published var settings = Settings() {
        didSet { if settings != oldValue { integralInteractionRevision = UUID() } }
    }
    @Published var applied = Settings() {
        didSet { if applied != oldValue { integralInteractionRevision = UUID() } }
    }
    @Published var window: ClosedRange<Double> {
        didSet { if window != oldValue { integralInteractionRevision = UUID() } }
    }
    @Published var marks = [Mark]() {
        didSet {
            integralInteractionRevision = UUID()
            if let id = selectedAnnotationID, !marks.contains(where: { $0.id == id }) {
                selectedAnnotationID = nil
            }
            peakWorkspace?.hostMarksChanged()
        }
    }
    @Published var tool = Tool.zoom {
        didSet { if tool != oldValue { integralInteractionRevision = UUID() } }
    }
    @Published var error: String?
    @Published var busy = false {
        didSet { if busy != oldValue { integralInteractionRevision = UUID() } }
    }
    @Published var status = "模拟谱已载入"
    @Published private(set) var documentRevision = UUID()
    @Published private(set) var calibration: ShiftCalibrationRecord?
    @Published private(set) var analysis = NMRAnalysisRecord()
    @Published private(set) var traceKey = UUID().uuidString
    @Published private(set) var peakWorkspace: NMRPeakWorkspace?
    @Published private(set) var peakIndex: NRPeakIndex?
    @Published private(set) var originalPPM: [Double]
    @Published private(set) var spectrumID = UUID()
    @Published private(set) var selectedAnnotationID: UUID? {
        didSet { if selectedAnnotationID != oldValue { peakWorkspace?.hostMarksChanged() } }
    }
    var selectedAnnotation: Mark? {
        guard let id = selectedAnnotationID else { return nil }
        return marks.first { $0.id == id }
    }
    var selectedIntegralID: UUID? {
        get { selectedAnnotation.flatMap { $0.isPeak ? nil : $0.id } }
        set {
            selectedAnnotationID = newValue.flatMap { id in
                marks.first { $0.id == id && !$0.isPeak }?.id
            }
        }
    }
    func pickAnnotation(_ id: UUID?, at version: StudioAnnotationVersion) {
        guard accepts(version) else { return }
        if let id, !marks.contains(where: { $0.id == id }) { return }
        if id != selectedAnnotationID { selectedAnnotationID = id }
    }

    // Invalidates in-flight mouse edits even when a transient change is reverted
    // before the next AppKit event. Selection and trial drawing do not advance it.
    private(set) var integralInteractionRevision = UUID()
    private(set) var peakBinding = UUID()
    private var unmountedFile: NMRPeakFile?
    private var peakFileForStorage: NMRPeakFile? { peakWorkspace?.file ?? unmountedFile }
    var unmountedGroupCount: Int { unmountedFile?.groups.count ?? 0 }
    @Published private(set) var referenceEdit: NRReferenceEdit?
    @Published private(set) var textReport: NMRReportDraft?
    private var referenceHistoryID: UUID?
    private var rawImport: StudioRawImport?
    private let importer = NMRAutoOpen(host: StudioImport())
    private var overlayLoaders: [UUID: NMRAutoOpen<StudioImport>] = [:]
    private var job = UUID()
    private(set) var projectURL: URL?
    @Published private(set) var reference: IntegrationReference?
    @Published private(set) var journal = SessionJournal()
    @Published private(set) var previewSpectrum: Spectrum? {
        didSet { integralInteractionRevision = UUID() }
    }
    private var previewOffset = 0.0
    @Published var showHistory = false
    @Published var showAdvancedProcessing = false
    @Published var showStackPanel = false
    @Published var showStructureAssignments = false
    @Published var showCarbonEditing = false
    @Published private(set) var structureAssignments = StructureAssignmentDocument()
    @Published private(set) var carbonEditing = CarbonEditingSettings()
    @Published var showIntegralsOverlay = false
    @Published var viewGain: Double = 1.0 {
        didSet {
            let clamped = min(1000.0, max(0.05, viewGain.isFinite ? viewGain : 1.0))
            if viewGain != clamped { viewGain = clamped }
        }
    }
    @Published var overlays: [OverlaySpectrum] = []
    @Published var stackMode: StackDisplayMode = .stacked
    @Published var stackSpacing: Double = 0.28
    @Published var pngWidth = 2400
    private var phaseCache: (lb: Double, fill: Int, data: Spectrum)?
    private var previewTask: Task<Void, Never>?
    private var savedMarker: SessionJournal.SaveMarker?
    var dirty: Bool {
        savedMarker != journal.saveMarker
    }
    private var snapshot: SessionSnapshot {
        SessionSnapshot(settings: applied, marks: marks, reference: reference,
                        calibration: calibration, analysis: analysis, peakFile: peakFileForStorage,
                        referenceEdit: referenceEdit, referenceHistoryID: referenceHistoryID, textReport: textReport,
                        traceKey: traceKey,
                        window: NMRBand(window.lowerBound, window.upperBound),
                        structureAssignments: structureAssignments, carbonEditing: carbonEditing)
    }
    var hasDraft: Bool { settings != applied }
    private func record(_ text: String) { journal.record(before:snapshot, description:text) }
    var displayOffset: Double { previewSpectrum == nil ? applied.offset : previewOffset }

    // Assignments preserve the values the user saw when making the association.
    // Re-referencing or deleting a source peak must not silently rewrite evidence.
    var currentStructureAssignments: StructureAssignmentDocument { structureAssignments }

    var availableStructurePeaks: [StructurePeakReference] {
        let acquisition = spectrumID.uuidString
        let experiment = dataset.experimentKind.title
        var result = marks.filter(\.isPeak).compactMap { mark -> StructurePeakReference? in
            let ppm = mark.lo + applied.offset
            guard ppm.isFinite else { return nil }
            return StructurePeakReference(id: acquisition + ":mark:" + mark.id.uuidString,
                                          label: "单峰", xPPM: ppm, yPPM: nil, experiment: experiment)
        }
        if let workspace = peakWorkspace, workspace.file.spectrumID == acquisition {
            for group in workspace.file.groups where workspace.why(group) == nil {
                let shift = group.approval?.rawShift ?? group.analysis.suggestedShift
                guard shift.valid else { continue }
                let ppm: Double
                let label: String
                switch shift {
                case .point(let value):
                    ppm = value + applied.offset
                    label = "峰组 · " + (group.approval?.multiplicity ?? group.analysis.suggestedMultiplicity).rawValue
                case .range(let range):
                    ppm = range.low / 2 + range.high / 2 + applied.offset
                    label = String(format: "峰组 · %.5f–%.5f ppm（范围中心）", locale: Locale(identifier: "en_US_POSIX"),
                                   range.low + applied.offset, range.high + applied.offset)
                }
                guard ppm.isFinite else { continue }
                result.append(StructurePeakReference(id: acquisition + ":group:" + group.id.uuidString,
                                                      label: label, xPPM: ppm, yPPM: nil, experiment: experiment))
            }
        }
        return result.sorted { $0.xPPM == $1.xPPM ? $0.id < $1.id : $0.xPPM > $1.xPPM }
    }

    // DEPT/APT sign interpretation needs actual maxima. A multiplet's reported
    // range midpoint may contain no signal and must never be used as a peak.
    var availableCarbonPeaks: [StructurePeakReference] {
        let acquisition = spectrumID.uuidString
        let experiment = dataset.experimentKind.title
        var result = marks.filter(\.isPeak).compactMap { mark -> StructurePeakReference? in
            let ppm = mark.lo + applied.offset
            guard ppm.isFinite else { return nil }
            return StructurePeakReference(id: acquisition + ":mark:" + mark.id.uuidString,
                                          label: "单峰", xPPM: ppm, yPPM: nil, experiment: experiment)
        }
        if let workspace = peakWorkspace, workspace.file.spectrumID == acquisition {
            for group in workspace.file.groups where workspace.why(group) == nil {
                for (index, component) in group.analysis.components.enumerated() {
                    let ppm = component.ppm + applied.offset
                    guard ppm.isFinite else { continue }
                    result.append(StructurePeakReference(id: acquisition + ":group:" + group.id.uuidString + ":line:" + String(index),
                                                          label: "峰组分峰 \(index + 1)", xPPM: ppm, yPPM: nil,
                                                          experiment: experiment))
                }
            }
        }
        return result.sorted { $0.xPPM == $1.xPPM ? $0.id < $1.id : $0.xPPM > $1.xPPM }
    }

    func setStructureAssignments(_ value: StructureAssignmentDocument) {
        guard !busy, !hasDraft, value != structureAssignments else { return }
        do { try value.validate() }
        catch { self.error = error.localizedDescription; return }
        record("更新结构式手工归属")
        structureAssignments = value
        status = "结构式手工归属已更新"
    }

    func setCarbonEditing(_ value: CarbonEditingSettings) {
        guard !busy, !hasDraft, value != carbonEditing else { return }
        do { try value.validate() }
        catch { self.error = error.localizedDescription; return }
        record("更新 DEPT / APT 判读设置")
        var next = value
        if next.mode != carbonEditing.mode || next.invertConvention != carbonEditing.invertConvention {
            next.phaseConfirmed = false
        }
        carbonEditing = next
        status = "DEPT / APT 判读设置已更新"
    }


    init(waitingForPracticeFile: Bool = false) {
        let initial: Dataset
        if waitingForPracticeFile {
            initial = Dataset(name: "等待打开练习谱", format: "教学工作区",
                              input: .spectrum(Spectrum(ppm: [10, -1], real: [0, 0])))
        } else {
            initial = .demo
        }
        let prepared = try! StudioImport.replay(initial)
        spectrum = prepared.spectrum; window = prepared.spectrum.range
        originalPPM = prepared.originalPPM
        installDocument(prepared, url: nil, message: waitingForPracticeFile ? "请选择教学 FID" : "模拟氢谱已载入")
    }
    var raw: Bool { if case .fid = dataset.input { return true }; return false }
    var complex: Bool { if case .spectrum(let s) = dataset.input { return s.imag != nil }; return true }
    var plot: PlotState { annotationPlot(selecting: selectedAnnotationID) }
    func bounds(_ m: Mark) -> ClosedRange<Double> { (m.lo+applied.offset)...(m.hi+applied.offset) }
    func openPanel() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = true
        p.prompt = "打开"; p.message = "选择 Bruker 样品/实验文件夹、fid、1r、2rr、双列谱图或 NMR Studio 工程。"
        if p.runModal() == .OK, let u = p.url { requestLoad(u) }
    }
    func mayReplace() -> Bool {
        guard !busy else { return false }
        guard dirty || hasDraft else { return true }
        let alert = NSAlert()
        alert.messageText = "保存当前工程的更改？"
        alert.informativeText = hasDraft ? "当前仍有未应用的参数。取消后可应用参数，再保存工程。" : "工程包含尚未保存的处理或测量记录。"
        if !hasDraft { alert.addButton(withTitle:"保存工程") }
        let cancel = alert.addButton(withTitle:"取消"); cancel.keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle:"放弃更改")
        let choice = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard alert.buttons.indices.contains(choice) else { return false }
        if alert.buttons[choice] === discard { return true }
        if alert.buttons[choice] === cancel { return false }
        return save()
    }
    func requestLoad(_ url: URL?) {
        var selected = url
        if let url {
            do {
                let candidates = try BrukerExperimentBrowser.experiments(in: url)
                if !candidates.isEmpty {
                    guard let choice = BrukerExperimentBrowser.choose(candidates) else { return }
                    selected = choice
                }
            } catch { self.error = error.localizedDescription; return }
        }
        if let selected, selected.pathExtension.lowercased() == "nmrstudio2d" || Bruker2DReader.canOpen(selected) {
            do { try NMR2DWindowController.open(selected) }
            catch { self.error = error.localizedDescription }
            return
        }
        if mayReplace() { load(selected) }
    }
    func openTutorialFID(_ tutorial: StudioTutorial) {
        guard tutorial.step == .openPractice, !busy else { return }
        let resources: URL
        if Bundle.main.bundleURL.pathExtension == "app", let bundled = Bundle.main.resourceURL {
            resources = bundled
        } else {
            // The command-line UI and processing checks run from the source root.
            resources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources")
        }
        load(resources.appendingPathComponent("Tutorial/乙酸乙酯/fid")) { [weak self] success in
            if success {
                tutorial.advance(from: .openPractice, to: .chooseReference)
            } else {
                let reason = self?.error ?? "没有读取到教学 FID。"
                tutorial.retry("读取失败。\(reason) 请重新选择教学 FID。")
                self?.error = nil
            }
        }
    }

    func load(_ url: URL?, completion: ((Bool) -> Void)? = nil) {
        cancelPreview()
        importer.cancel()
        let id = UUID()
        job = id; busy = true; error = nil
        if let url {
            importer.open(NMROpenRequest(url), commit: { [weak self] opened in
                guard let self, self.job == id else { return }
                self.installDocument(opened.document, url: url, message: opened.status)
                self.busy = false
                completion?(true)
            }, failure: { [weak self] reason in
                guard let self, self.job == id else { return }
                self.error = reason
                self.busy = false
                completion?(false)
            })
        } else {
            Task {
                do {
                    let doc = try await Task.detached(priority: .userInitiated) { try StudioImport.replay(.demo) }.value
                    guard job == id else { return }
                    installDocument(doc, url: nil, message: "模拟氢谱已载入")
                } catch { if job == id { self.error = error.localizedDescription } }
                if job == id {
                    busy = false
                    completion?(error == nil)
                }
            }
        }
    }

    private func installDocument(_ doc: StudioImportSnapshot, url: URL?, message: String) {
        let project = doc.project
        dataset = doc.dataset; spectrum = doc.spectrum; originalPPM = doc.originalPPM
        spectrumID = doc.spectrumID; peakIndex = doc.peakIndex
        window = spectrum.range
        settings = doc.settings; applied = doc.settings
        marks = project?.marks ?? []; tool = .zoom
        selectedIntegralID = nil
        viewGain = 1.0
        documentRevision = UUID()
        calibration = project?.calibration; referenceEdit = project?.referenceEdit; referenceHistoryID = nil
        textReport = project?.textReport
        structureAssignments = project?.structureAssignments ?? StructureAssignmentDocument()
        carbonEditing = project?.carbonEditing ?? CarbonEditingSettings.inferred(from: dataset.pulseProgram)
        if let stored = project?.analysis { analysis = stored }
        else {
            var initial = NMRAnalysisRecord()
            initial.marksOriginalPPM = marks.filter(\.isPeak).map(\.lo)
            analysis = initial
        }
        traceKey = project?.traceKey ?? UUID().uuidString
        projectURL = project == nil ? nil : url
        phaseCache = nil
        reference = project?.reference
        rawImport = doc.rawImport
        installPeakWorkspace(trace: doc.peakTrace, file: project?.peaks)
        let events = project?.history ?? doc.rawImport.map { [OperationRecord(id: UUID(), date: Date(), text: $0.auditNote)] } ?? []
        journal.start(history: events)
        savedMarker = journal.saveMarker
        if let p = project {
            let lo = max(p.zoomLow, spectrum.range.lowerBound), hi = min(p.zoomHigh, spectrum.range.upperBound)
            if lo < hi { window = lo...hi }
        }
        status = message
    }

    private func installPeakWorkspace(trace: NMRSpectrum1D?, file: NMRPeakFile?) {
        let token = UUID(), doc = documentRevision, sid = spectrumID.uuidString
        peakBinding = token
        guard let trace, trace.stamp.spectrumID == sid,
              file == nil || file?.spectrumID == sid else {
            unmountedFile = file
            peakWorkspace = nil
            return
        }
        unmountedFile = nil
        let current: () -> Workbench? = { [weak self] in
            guard let self, self.peakBinding == token, self.documentRevision == doc,
                  self.spectrumID.uuidString == sid, self.peakWorkspace?.file.spectrumID == sid else { return nil }
            return self
        }
        peakWorkspace = NMRPeakWorkspace(trace: trace, referenceDelta: applied.offset,
            file: file ?? NMRPeakFile(spectrumID: sid),
            selectedMark: {
                guard let host = current(), let id = host.selectedIntegralID else { return nil }
                return host.integralSnapshot(id.uuidString)
            }, lookupMark: { current()?.integralSnapshot($0) }, willCommit: { title in
                guard let host = current(), !host.busy, !host.hasDraft else {
                    throw NMRError("峰组工作区已变更，或谱图正在更新。")
                }
                host.record(title)
            })
    }

    func integralSnapshot(_ token: String) -> NMRMarkSnapshot? {
        guard let id = UUID(uuidString: token), let mark = marks.first(where: { $0.id == id && !$0.isPeak }) else { return nil }
        return NMRMarkSnapshot(id: token, spectrumID: spectrumID.uuidString, signedArea: spectrum.area(bounds(mark)))
    }

    private func installSpectrum(_ new: Spectrum, settings: Settings) {
        let delta = settings.offset - applied.offset
        let lo = max(new.range.lowerBound, window.lowerBound + delta)
        let hi = min(new.range.upperBound, window.upperBound + delta)
        window = lo < hi ? lo...hi : new.range
        if new.ppm != spectrum.ppm || new.real != spectrum.real { traceKey = UUID().uuidString }
        applied = settings; self.settings = settings; spectrum = new
        try? peakWorkspace?.setReferenceDelta(settings.offset)
    }

    func apply(_ new: Settings, action: String = "处理", operation: NMRProcessingAction = .applySettings) {
        guard !busy else { return }
        cancelPreview()
        let id = UUID(), d = dataset
        job = id; busy = true
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try runProcessing(d, new, action: operation)
                }.value
                guard job == id else { return }
                if result.shouldJournal && applied != result.settings {
                    let diff = SessionJournal.changeDescription(from: applied, to: result.settings)
                    record(action + " · " + diff + " · " + result.message)
                    if applied.p0 != result.settings.p0 || applied.p1 != result.settings.p1 || spectrum.real != result.displaySpectrum.real {
                        carbonEditing.phaseConfirmed = false
                    }
                    if applied.offset != result.settings.offset { calibration = nil }
                    let oldFile = peakFileForStorage
                    originalPPM = result.originalPPM
                    installSpectrum(result.displaySpectrum, settings: result.settings)
                    let updated = StudioImportSnapshot(dataset: dataset, settings: applied, spectrum: spectrum,
                                                       originalPPM: originalPPM, spectrumID: spectrumID)
                    peakIndex = updated.peakIndex
                    installPeakWorkspace(trace: updated.peakTrace, file: oldFile)
                } else {
                    settings = applied
                }
                status = result.message
                if let fit = result.fit {
                    status = "调相已应用（\(fit.regions) 个峰区" + (fit.fittedFirstOrder ? "）" : "，保留 ph1）")
                    if operation == .phaseAndBaseline { status += " · " + result.baseline.title }
                }
            } catch {
                if job == id { self.error = error.localizedDescription; settings = applied }
            }
            if job == id { busy = false }
        }
    }

    func calibrate(_ proposed: ShiftCalibrationRecord) throws {
        guard !busy, !hasDraft, proposed.previousOffsetPPM == applied.offset,
              proposed.offsetPPM.isFinite, abs(proposed.offsetPPM) <= 1e5 else {
            throw NMRError("谱图状态已改变或偏移超出可用范围，请重新定标。")
        }
        guard calibration != proposed || applied.offset != proposed.offsetPPM else { return }
        let raw = originalPPM
        _ = try CalibrationAxis(rawDescendingPPM: raw).displayedRange(offset: proposed.offsetPPM)
        let axis = raw.map { $0 + proposed.offsetPPM }
        let result = Spectrum(ppm: axis, real: spectrum.real)
        var new = applied
        new.offset = proposed.offsetPPM
        record(String(format: "化学位移定标 · %@ · %.5f → %.5f ppm",
                      proposed.reference.material, proposed.measuredDisplayPPM, proposed.targetPPM))
        calibration = proposed
        referenceEdit = nil; referenceHistoryID = nil
        installSpectrum(result, settings: new)
        status = String(format: "定标已应用 · 累计偏移 %+.5f ppm", new.offset)
    }

    func resetCalibration() {
        guard !busy, !hasDraft, applied.offset != 0 || calibration != nil else { return }
        let axis = originalPPM
        guard (try? CalibrationAxis(rawDescendingPPM: axis).displayedRange(offset: 0)) != nil else {
            error = "原始 ppm 轴无法恢复。"; return
        }
        var new = applied; new.offset = 0
        record("重置化学位移定标")
        calibration = nil
        referenceEdit = nil; referenceHistoryID = nil
        installSpectrum(Spectrum(ppm: axis, real: spectrum.real), settings: new)
        status = "化学位移定标已重置"
    }

    func applyAnalysis(_ next: NMRAnalysisRecord) {
        guard !busy, !hasDraft else { return }
        if let gain = next.displayGain {
            let maxMagnitude = spectrum.real.reduce(0) { max($0, abs($1)) }
            guard gain.isFinite, gain > 0, maxMagnitude * gain < Double.greatestFiniteMagnitude / 4 else {
                error = "缩放后的强度超出显示范围。"; return
            }
        }
        let oldBand = analysisViewRecord.cropOriginalPPM
        record("更新区域分析")
        // The analysis view appends the evidence after its validation callbacks.
        // Commit the evidence and main-list mark in this same undo step.
        for evidence in next.integrals.dropFirst(analysis.integrals.count) where evidence.traceKey == traceKey {
            let mark = Mark(lo: evidence.originalPPM.lo, hi: evidence.originalPPM.hi)
            marks.append(mark)
            if evidence.setsReference, let target = evidence.relative?.reference.target {
                reference = IntegrationReference(markID: mark.id, target: target)
            }
        }
        for ppm in next.marksOriginalPPM where !marks.contains(where: { $0.isPeak && $0.lo == ppm }) {
            marks.append(Mark(lo: ppm, hi: ppm))
        }
        let deleted = Set(analysis.marksOriginalPPM).subtracting(next.marksOriginalPPM)
        marks.removeAll { $0.isPeak && deleted.contains($0.lo) }
        if next.cropOriginalPPM != oldBand {
            if let band = next.cropOriginalPPM {
                let lo = max(spectrum.range.lowerBound, band.lo + applied.offset)
                let hi = min(spectrum.range.upperBound, band.hi + applied.offset)
                if lo < hi { window = lo...hi }
            } else { window = spectrum.range }
        }
        analysis = next
        status = "区域分析已更新"
    }

    var analysisViewRecord: NMRAnalysisRecord {
        var result = analysis
        if result.cropOriginalPPM == nil && window != spectrum.range {
            result.cropOriginalPPM = NMRBand(window.lowerBound - applied.offset, window.upperBound - applied.offset)
        }
        return result
    }

    func select(_ tool: Tool, region: ClosedRange<Double>) {
        guard !busy else { return }
        switch tool {
        case .zoom:
            let delta = displayOffset - applied.offset
            let lo = max(spectrum.range.lowerBound, region.lowerBound - delta)
            let hi = min(spectrum.range.upperBound, region.upperBound - delta)
            guard lo < hi, spectrum.nearest(hi) != spectrum.nearest(lo) else { return }
            window = lo...hi
        case .peak:
            let range = spectrum.nearest(region.upperBound)...spectrum.nearest(region.lowerBound)
            guard let index = range.max(by:{ abs(spectrum.real[$0]) < abs(spectrum.real[$1]) }) else { return }
            let value = spectrum.ppm[index]-applied.offset
            guard !marks.contains(where:{ $0.isPeak && $0.lo == value }) else { return }
            record(String(format:"标峰 %.5f ppm", spectrum.ppm[index]))
            marks.append(Mark(lo:value,hi:value))
            analysis.marksOriginalPPM.append(value)
        case .integral:
            guard region.lowerBound < region.upperBound else { return }
            record(String(format:"新增积分 %.5f 至 %.5f ppm", region.upperBound, region.lowerBound))
            marks.append(Mark(lo:region.lowerBound-applied.offset,hi:region.upperBound-applied.offset))
        }
    }
    @discardableResult func save(asNew: Bool = false, destination: URL? = nil) -> Bool {
        guard !busy else { return false }
        guard !hasDraft else { error = "请先应用或放弃预览参数，再保存工程。"; return false }
        var dest = destination ?? (asNew ? nil : projectURL)
        if dest == nil {
            let p = NSSavePanel()
            p.allowedContentTypes = [UTType(filenameExtension:"nmrstudio") ?? .data]
            p.nameFieldStringValue = dataset.name + ".nmrstudio"
            guard p.runModal() == .OK else { return false }
            dest = p.url
        }
        guard let url = dest else { return false }
        do {
            try saveProject(to:url)
            status = "工程已保存 · " + url.lastPathComponent
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func saveProject(to url: URL) throws {
        let p = try StudioProject(dataset:dataset,settings:applied,marks:marks,window:window,history:journal.history,reference:reference,
                                  calibration:calibration, analysis:analysis, traceKey:traceKey, spectrumID:spectrumID,
                                  rawImport:rawImport, peaks:peakFileForStorage, referenceEdit:referenceEdit, textReport:textReport,
                                  structureAssignments: currentStructureAssignments, carbonEditing: carbonEditing)
        try p.save(to:url)
        projectURL = url; savedMarker = journal.saveMarker
    }
    func quickPhase() { apply(applied, action: "相位校正", operation: .phaseOnly) }
    func quickProcess() { apply(applied, action: "相位＋基线", operation: .phaseAndBaseline) }
    func correctBaseline() { apply(applied, action: "基线校正", operation: .baselineOnly) }

    @discardableResult
    func export(_ kind: String, destination: URL? = nil) -> URL? {
        guard !busy else { return nil }
        guard !hasDraft else { error = "请先应用或放弃预览参数，再导出。"; return nil }
        let version = annotationVersion, visible = window, width = pngWidth
        let usesWindow = kind == "range" || kind == "pdf" || kind == "png"
        let url: URL
        if let destination { url = destination }
        else {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [kind == "png" ? .png : kind == "pdf" ? .pdf : .commaSeparatedText]
            panel.nameFieldStringValue = dataset.name.replacingOccurrences(of:"/",with:"-") + (kind == "analysis" ? "-analysis.csv" : kind == "marks" ? "-measurements.csv" : kind == "range" ? "-range.csv" : "." + kind)
            guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
            url = chosen
        }
        guard accepts(version), !hasDraft, !usesWindow || window == visible,
              kind != "png" || width == pngWidth else {
            error = "导出期间谱图或范围已改变，请重新导出。"
            return nil
        }
        do {
            try writeExport(kind, to: url)
            status = "已导出 · \(url.lastPathComponent)"
            return url
        } catch { self.error = error.localizedDescription; return nil }
    }
    private var annotatedPlot: PlotState { annotationPlot(selecting: nil) }
    func writeExport(_ kind:String, to url:URL) throws {
        switch kind {
        case "png": try PlotExport.png(annotatedPlot,width:pngWidth,to:url)
        case "pdf": try PlotView.pdf(annotatedPlot,to:url)
        case "analysis": try analysis.analysisCSV(currentKey: traceKey).write(to: url, atomically: true, encoding: .utf8)
        case "csv", "range", "marks":
            let text = kind == "csv" ? spectrum.csv() : kind == "range" ? PlotExport.csv(spectrum,in:window) : measurementCSV()
            try text.write(to:url,atomically:true,encoding:.utf8)
        default: throw NMRError("未知导出格式。")
        }
    }
    func measurementCSV() -> String {
        var csv = "type,high_ppm,low_ppm,intensity,area_au_ppm,relative_area,is_reference\n"
        for m in marks {
            let b = bounds(m)
            if m.isPeak {
                csv += "peak,\(b.upperBound),\(b.lowerBound),\(spectrum.real[spectrum.nearest(b.upperBound)]),,,\n"
            } else {
                csv += "integral,\(b.upperBound),\(b.lowerBound),,\(spectrum.area(b)),\(relativeArea(m).map { String($0) } ?? ""),\(reference?.markID == m.id)\n"
            }
        }
        return csv
    }

    func delete(_ mark:Mark) {
        guard !busy, marks.contains(where: { $0.id == mark.id }) else { return }
        record(SessionJournal.markDescription(for:mark,adding:false,offset:applied.offset))
        marks.removeAll { $0.id == mark.id }
        if reference?.markID == mark.id { reference = nil }
        if mark.isPeak { analysis.marksOriginalPPM.removeAll { $0 == mark.lo } }
        status = "已删除测量"
    }

    func relativeArea(_ mark:Mark) -> Double? {
        guard !mark.isPeak, let ref = reference, let anchor = marks.first(where: { $0.id == ref.markID }) else { return nil }
        return SessionJournal.relativeArea(spectrum.area(bounds(mark)), referenceArea:spectrum.area(bounds(anchor)), target:ref.target)
    }

    func editIntegral(_ mark:Mark, bounds b:ClosedRange<Double>, target:Double?) {
        guard !busy, !mark.isPeak, let i = marks.firstIndex(where:{ $0.id == mark.id }),
              b.lowerBound < b.upperBound, spectrum.range.contains(b.lowerBound), spectrum.range.contains(b.upperBound) else { return }
        if let t = target, SessionJournal.relativeArea(spectrum.area(b),referenceArea:spectrum.area(b),target:t) == nil {
            error = "参考积分面积必须非零且有限，归一值须为正数。"; return
        }
        var next = Mark(lo:b.lowerBound-applied.offset,hi:b.upperBound-applied.offset)
        next.id = mark.id
        let originalBounds = bounds(mark)
        let previousRef = reference
        let newRef = IntegrationReference.updating(previousRef, for:mark.id, target:target)
        guard originalBounds != b || previousRef != newRef else { return }
        var message = String(format:"积分 %.5f…%.5f → %.5f…%.5f ppm",originalBounds.upperBound,originalBounds.lowerBound,b.upperBound,b.lowerBound)
        if let t = target { message += String(format:"；参考积分 = %.5g",t) }
        else if previousRef?.markID == mark.id { message += "；取消参考积分" }
        record(message); marks[i] = next; reference = newRef; status = "积分已更新"
    }

    func adjustViewGain(by factor: Double) {
        guard factor.isFinite, factor > 0 else { return }
        let next = min(1000.0, max(0.05, viewGain * factor))
        if abs(next - 1.0) < 0.03 {
            viewGain = 1.0
        } else {
            viewGain = next
        }
    }

    func resetViewGain() {
        viewGain = 1.0
    }

    func panWindow(byFraction fraction: Double) {
        guard !busy, fraction.isFinite, fraction != 0 else { return }
        let limits = spectrum.range
        let old = window
        let width = old.upperBound - old.lowerBound
        let total = limits.upperBound - limits.lowerBound
        guard width > 0, width < total - 1e-9 else { return }
        // Positive fraction pans right (towards lower ppm on descending axis).
        let delta = -fraction * width
        let lo = max(limits.lowerBound, min(limits.upperBound - width, old.lowerBound + delta))
        let hi = min(limits.upperBound, lo + width)
        guard lo < hi, abs(lo - old.lowerBound) > 1e-12 else { return }
        window = lo...hi
    }

    func zoomWindow(by factor: Double, around anchorPPM: Double? = nil) {
        guard !busy, factor.isFinite, factor > 0 else { return }
        let limits = spectrum.range
        let old = window
        let width = old.upperBound - old.lowerBound
        let total = limits.upperBound - limits.lowerBound
        let next = min(total, width * factor)
        if next >= total * 0.999 {
            if window != limits { window = limits }
            return
        }
        let anchor: Double
        if let anchorPPM, old.contains(anchorPPM) {
            anchor = anchorPPM
        } else {
            anchor = (old.lowerBound + old.upperBound) / 2
        }
        let ratio = (old.upperBound - anchor) / max(1e-12, width)
        var hi = anchor + ratio * next
        var lo = hi - next
        if lo < limits.lowerBound {
            lo = limits.lowerBound
            hi = min(limits.upperBound, lo + next)
        } else if hi > limits.upperBound {
            hi = limits.upperBound
            lo = max(limits.lowerBound, hi - next)
        }
        guard lo < hi, spectrum.nearest(lo) != spectrum.nearest(hi) else { return }
        window = lo...hi
    }

    func openOverlayPanel() {
        guard !busy else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.prompt = "添加到叠谱"
        p.message = "选择一张或多张对比谱图（Bruker 实验文件夹、fid、1r、双列谱图或 .nmrstudio 工程）。"
        if p.runModal() == .OK {
            for url in p.urls {
                addOverlay(from: url)
            }
        }
    }

    func addOverlay(from url: URL) {
        guard !busy else { return }
        let color = OverlaySpectrum.palette[overlays.count % OverlaySpectrum.palette.count]
        let token = UUID()
        let loader = NMRAutoOpen(host: StudioImport())
        overlayLoaders[token] = loader
        loader.open(NMROpenRequest(url), commit: { [weak self] opened in
            guard let self else { return }
            self.overlayLoaders.removeValue(forKey: token)
            let item = OverlaySpectrum(
                id: UUID(),
                name: opened.document.dataset.name,
                format: opened.document.dataset.format,
                spectrum: opened.document.spectrum,
                colorHex: color
            )
            self.overlays.append(item)
            self.status = "已添加叠谱 · \(item.name)"
        }, failure: { [weak self] reason in
            self?.overlayLoaders.removeValue(forKey: token)
            self?.error = "无法添加叠谱：\(reason)"
        })
    }

    func removeOverlay(_ id: UUID) {
        overlays.removeAll { $0.id == id }
    }

    func toggleOverlay(_ id: UUID) {
        guard let i = overlays.firstIndex(where: { $0.id == id }) else { return }
        overlays[i].visible.toggle()
    }

    func setOverlayScale(_ id: UUID, scale: Double) {
        guard let i = overlays.firstIndex(where: { $0.id == id }), scale.isFinite, scale > 0 else { return }
        overlays[i].scale = min(100, max(0.05, scale))
    }

    func clearOverlays() {
        overlays.removeAll()
    }

    func undo() {
        guard !busy, !hasDraft, journal.canUndo else { return }
        var nextJournal = journal
        guard let previous = nextJournal.undo(current: snapshot) else { return }
        restoreSnapshot(previous, nextJournal: nextJournal, statusText: "已撤销上一步")
    }

    func redo() {
        guard !busy, !hasDraft, journal.canRedo else { return }
        var nextJournal = journal
        guard let target = nextJournal.redo(current: snapshot) else { return }
        restoreSnapshot(target, nextJournal: nextJournal, statusText: "已重做上一步")
    }

    private func restoreSnapshot(_ target: SessionSnapshot, nextJournal: SessionJournal, statusText: String) {
        let d = dataset, id = UUID(), old = applied
        job = id; busy = true; cancelPreview()
        let existing = spectrum
        Task {
            do {
                var oldShape = old
                var targetShape = target.settings
                oldShape.offset = 0; targetShape.offset = 0
                let replacement: StudioImportSnapshot?
                let next: Spectrum
                if targetShape == oldShape {
                    replacement = nil
                    next = target.settings.offset == old.offset ? existing :
                        Spectrum(ppm: originalPPM.map { $0 + target.settings.offset }, real: existing.real)
                } else {
                    let currentID = spectrumID
                    let restoredSettings = target.settings
                    let doc = try await Task.detached(priority: .userInitiated) {
                        try StudioImport.replay(d, settings: restoredSettings, id: currentID)
                    }.value
                    replacement = doc
                    next = doc.spectrum
                }
                guard job == id else { return }
                if let replacement {
                    originalPPM = replacement.originalPPM; peakIndex = replacement.peakIndex
                    applied = target.settings
                    installPeakWorkspace(trace: replacement.peakTrace, file: target.peakFile)
                } else {
                    // An editor retained across undo/redo must not commit into the
                    // restored file, even if both files contain the same IDs.
                    installPeakWorkspace(trace: peakWorkspace?.trace, file: target.peakFile)
                    try? peakWorkspace?.setReferenceDelta(target.settings.offset)
                }
                let lo = max(next.range.lowerBound, target.window.lo)
                let hi = min(next.range.upperBound, target.window.hi)
                window = lo < hi ? lo...hi : next.range
                spectrum = next; settings = target.settings; applied = target.settings
                marks = target.marks; reference = target.reference; journal = nextJournal
                calibration = target.calibration; analysis = target.analysis; traceKey = target.traceKey
                referenceEdit = target.referenceEdit; referenceHistoryID = target.referenceHistoryID
                textReport = target.textReport
                structureAssignments = target.structureAssignments ?? StructureAssignmentDocument()
                carbonEditing = target.carbonEditing ?? CarbonEditingSettings.inferred(from: dataset.pulseProgram)
                status = statusText
            } catch { if job == id { self.error = error.localizedDescription } }
            if job == id { busy = false }
        }
    }

    func cancelPreview() {
        previewTask?.cancel(); previewTask=nil; previewSpectrum=nil
    }

    func refreshPreview(enabled:Bool) {
        previewTask?.cancel()
        guard enabled, complex, !busy, settings.p0 != applied.p0 || settings.p1 != applied.p1 else {
            previewSpectrum=nil; return
        }
        let draft=settings, d=dataset, id=job, cached=phaseCache
        let lb = draft.options.lbOverride ?? draft.savedAutomaticLB ?? d.nucleus.defaultLBHz
        guard (0...10000).contains(draft.lb), abs(draft.offset) <= 1e5,
              abs(draft.p0) <= 1e5, abs(draft.p1) <= 1e5 else { previewSpectrum=nil; return }
        previewTask = Task {
            do {
                try await Task.sleep(nanoseconds:45_000_000)
                let (quad,result) = try await Task.detached(priority:.userInitiated) {
                    let quad:Spectrum
                    if let cached, cached.lb == lb, cached.fill == draft.fill { quad=cached.data }
                    else {
                        switch d.input {
                        case .spectrum(let s): quad=s
                        case .fid(let f): quad=try f.transform(lb:lb,fill:draft.fill)
                        }
                    }
                    return try (quad,runProcessing(d, draft, action: .applySettings, cachedFFT: quad).displaySpectrum)
                }.value
                try Task.checkCancellation()
                guard id == job, draft == settings else { return }
                phaseCache=(lb,draft.fill,quad)
                previewOffset=draft.offset; previewSpectrum=result
            } catch is CancellationError { }
              catch { if !Task.isCancelled, id == job { self.error=error.localizedDescription } }
        }
    }
}

@MainActor
extension Workbench {
    var referenceScope: NRScope { referenceScope(nucleus: dataset.nucleus) }

    func referenceScope(nucleus: NMRNucleus) -> NRScope {
        NRScope(spectrumID: spectrumID.uuidString, axisID: traceKey, revision: 0,
                nucleus: nucleus, offsetPPM: applied.offset,
                sampleSolventID: StudioReferences.solventID(dataset.solvent),
                sampleSolventDisplay: StudioReferences.solventName(dataset.solvent))
    }

    var undoableReferenceID: UUID? {
        guard journal.canUndo, referenceHistoryID == journal.history.last?.id else { return nil }
        return referenceEdit?.id
    }

    func applyReference(_ edit: NRReferenceEdit) throws {
        let nucleus: NMRNucleus = edit.scope.nucleusKey == "1H" ? .proton : edit.scope.nucleusKey == "13C" ? .carbon13 : .unknown
        guard (dataset.nucleus == .unknown || dataset.nucleus == nucleus),
              edit.scope == referenceScope(nucleus: nucleus), spectrum.range.contains(edit.pick.observedPPM) else {
            throw NMRError("参考点或谱图已变化，请重新选择。")
        }
        let axis = CalibrationAxis(rawDescendingPPM: originalPPM)
        let measure: CalibrationObservation = .typedDisplay(edit.pick.observedPPM)
        let base = try ShiftCalibration.propose(axis: axis, nucleus: nucleus,
            currentOffset: applied.offset, observation: measure,
            target: .manual(.custom, ppm: edit.target.ppm, detail: edit.target.material))
        let target = edit.target
        let line = ReferenceLine(id: target.id, solventID: target.solventID, material: target.material,
                                 nucleus: nucleus, site: target.site, ppm: target.ppm, note: target.note, source: target.source)
        let attributed = ShiftCalibrationRecord(version: base.version, nucleus: base.nucleus, pick: base.pick,
            measuredDisplayPPM: base.measuredDisplayPPM, targetPPM: base.targetPPM, deltaPPM: base.deltaPPM,
            previousOffsetPPM: base.previousOffsetPPM, offsetPPM: base.offsetPPM, reference: line)
        try calibrate(attributed)
        referenceEdit = edit
        referenceHistoryID = journal.history.last?.id
    }

    func undoReference(_ scope: NRScope, id: UUID) throws {
        let nucleus: NMRNucleus = scope.nucleusKey == "1H" ? .proton : scope.nucleusKey == "13C" ? .carbon13 : .unknown
        guard scope == referenceScope(nucleus: nucleus), id == undoableReferenceID, !busy, !hasDraft else {
            throw NMRError("此定标记录已不是可撤销的最后一步。")
        }
        undo()
    }

    func makeTextReport(nucleus: NMRReportNucleus? = nil) throws -> NMRReportDraft {
        guard !busy, !hasDraft else {
            throw NMRError("请等待谱图处理完成，并先应用或放弃预览参数。")
        }
        let native = dataset.nucleus == .proton ? NMRReportNucleus.proton
            : dataset.nucleus == .carbon13 ? .carbon13 : nil
        guard let chosen = native ?? nucleus else { throw NMRError("请先选择报表核种。") }

        return try StudioReport.makeDraft(dataset: dataset, id: spectrumID, sampleID: spectrumID,
                                          nucleus: chosen, marks: marks, displayed: spectrum,
                                          referenceDelta: applied.offset, file: peakFileForStorage,
                                          trace: peakWorkspace?.trace, traceKey: traceKey,
                                          reference: reference, from: textReport)
    }

    func saveTextReport(_ draft: NMRReportDraft) {
        guard let primary = draft.spectra.first, primary.id == spectrumID else {
            error = "已切换谱图，请重新打开专业谱图文本。"
            return
        }
        do {
            let current = try makeTextReport(nucleus: primary.nucleus)
            guard let source = draft.sourceSpectrum, source == current.sourceSpectrum else {
                throw NMRError("源测量或参考坐标已经变化。请关闭报表，重新打开并核对。")
            }
            guard draft != textReport else { return }
            record("保存专业谱图文本草稿")
            textReport = draft
        } catch {
            self.error = error.localizedDescription
        }
    }
}
