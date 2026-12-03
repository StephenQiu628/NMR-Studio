import SwiftUI
import AppKit

@MainActor
struct StudioView: View {
    @ObservedObject var w: Workbench
    let initialTool: NMRSimpleTool
    @StateObject private var session: StudioTutorialSession
    @AppStorage("NMRStudio.appearance") private var storedAppearance = "dark"
    @Environment(\.colorScheme) private var colorScheme

    init(w: Workbench, initialTool: NMRSimpleTool = .zoom, session: StudioTutorialSession? = nil) {
        self.w = w
        self.initialTool = initialTool
        _session = StateObject(wrappedValue: session ?? StudioTutorialSession())
    }

    private var appearance: StudioAppearance {
        StudioAppearance(rawValue: storedAppearance) ?? .dark
    }

    var body: some View {
        let colors = StudioColors(dark: (appearance.colorScheme ?? colorScheme) == .dark)
        ZStack {
            DocumentStudio(w: w, document: w.documentRevision, initialTool: initialTool,
                           startTutorial: { session.start() })
                .id(w.documentRevision)
                .disabled(session.practice != nil)
                .allowsHitTesting(session.practice == nil)
                .accessibilityHidden(session.practice != nil)
                .opacity(session.practice == nil ? 1 : 0)
            if let practice = session.practice {
                PracticeStudio(w: practice.workbench, tutorial: practice.tutorial, end: session.end)
            }
        }
        .font(.system(size: 17))
        .foregroundStyle(colors.text)
        .frame(minWidth: 1040, idealWidth: 1280, minHeight: 700, idealHeight: 820)
        .background(colors.background)
        .background(StudioWindowAppearance(appearance: appearance).frame(width: 0, height: 0))
        .onOpenURL { url in
            guard !w.busy, url.isFileURL else { return }
            session.end()
            w.requestLoad(url)
        }
        .sheet(isPresented: $w.showHistory) {
            OperationHistoryView(w: w).studioTheme()
        }
        .sheet(isPresented: $w.showAdvancedProcessing) {
            StudioAdvancedProcessingSheet(w: w).studioTheme()
        }
        .sheet(isPresented: $w.showStackPanel) {
            StudioStackManagerSheet(w: w).studioTheme()
        }
        .sheet(isPresented: $w.showStructureAssignments) {
            VStack(spacing: 0) {
                HStack { Spacer(); Button("关闭") { w.showStructureAssignments = false }.keyboardShortcut(.cancelAction) }
                    .padding([.top, .horizontal], 16)
                StructureAssignmentView(document: Binding(get: { w.currentStructureAssignments }, set: { w.setStructureAssignments($0) }),
                                        availablePeaks: w.availableStructurePeaks)
            }.studioTheme()
        }
        .sheet(isPresented: $w.showCarbonEditing) {
            CarbonEditingSheet(w: w).studioTheme()
        }
        .alert("操作未完成", isPresented: Binding(
            get: { w.error != nil },
            set: { if !$0 { w.error = nil } }
        )) {
            Button("确定", role: .cancel) { w.error = nil }
        } message: {
            Text(w.error ?? "")
        }
        .tint(colors.accent)
        .preferredColorScheme(appearance.colorScheme)
    }
}

@MainActor
private struct PracticeStudio: View {
    @ObservedObject var w: Workbench
    let tutorial: StudioTutorial
    let end: () -> Void

    var body: some View {
        DocumentStudio(w: w, document: w.documentRevision, tutorial: tutorial, endTutorial: end)
            .id(w.documentRevision)
            .alert("练习操作未完成", isPresented: Binding(get: { w.error != nil },
                                                  set: { if !$0 { w.error = nil } })) {
                Button("确定") { w.error = nil }
            } message: { Text(w.error ?? "") }
    }
}

// Workbench and its nested peak workspace publish independently. Build the
// plot inside this observation, not upstream with a stale PlotState.
@MainActor
private struct PeakFileReader<Content: View>: View {
    @ObservedObject var groups: NMRPeakWorkspace
    let content: (NMRPeakWorkspace) -> Content
    var body: some View { content(groups) }
}

@MainActor
private struct DocumentStudio: View {
    private typealias Version = StudioAnnotationVersion

    private struct IntegralRequest: Identifiable {
        let id = UUID()
        let version: Version
        let markID: UUID
        let bounds: ClosedRange<Double>
        let limits: ClosedRange<Double>
        let target: Double?
    }

    private struct ReviewRequest: Identifiable {
        let id = UUID()
        let workspace: NMRPeakWorkspace
    }

    private final class ReportRequest: Identifiable {
        let id = UUID()
        let draft: NMRReportDraft
        var version: Version

        init(draft: NMRReportDraft, version: Version) {
            self.draft = draft
            self.version = version
        }
    }

    private enum Question {
        case reportNucleus(Version)
        case delete(Version, UUID, String)

        var title: String {
            switch self {
            case .reportNucleus: return "选择报表核种"
            case .delete: return "删除所选标注？"
            }
        }
    }

    private struct InteractionID: Hashable {
        let version: Version
        let appliedWindow: ClosedRange<Double>
        let mode: NMRSimpleTool
        let integralRevision: UUID
    }

    @ObservedObject var w: Workbench
    let document: UUID
    @ObservedObject private var tutorial: StudioTutorial
    let startTutorial: (() -> Void)?
    let endTutorial: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @State private var tool: NMRSimpleTool
    @State private var armedInitialTool = false
    @State private var referenceNucleus = NMRNucleus.proton
    @State private var integralRequest: IntegralRequest?
    @State private var reviewRequest: ReviewRequest?
    @State private var reportRequest: ReportRequest?
    @State private var question: Question?
    @State private var dropTargeted = false

    init(w: Workbench, document: UUID, initialTool: NMRSimpleTool = .zoom,
         tutorial: StudioTutorial? = nil, startTutorial: (() -> Void)? = nil,
         endTutorial: @escaping () -> Void = {}) {
        self.tutorial = tutorial ?? .inactive
        self.startTutorial = startTutorial
        self.endTutorial = endTutorial
        self.w = w
        self.document = document
        _tool = State(initialValue: initialTool)
    }

    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }

    var body: some View {
        let version = w.annotationVersion
        let step = tutorial.step
        let normalStatus = w.busy ? "正在读取或处理谱图…" : w.status + (w.dirty ? " · 未保存" : "")
        NMRPrimaryControls(
            tool: $tool, hasDocument: true,
            status: step == nil ? normalStatus : (w.busy ? "正在读取教学 FID 并自动处理…" :
                step == .chooseReference ? w.status : "教学练习谱 · 乙酸乙酯"),
            isBusy: w.busy, isTeaching: step != nil, canChooseIntegral: step == .chooseIntegral,
            startTutorial: startTutorial,
            liveScope: { w.accepts(version) && document == version.document ? version : nil },
            open: {
                guard !w.busy, w.documentRevision == document else { return }
                if step == .openPractice { w.openTutorialFID(tutorial) }
                else if step == nil { w.openPanel() }
            },
            save: { _ in saveDocument() },
            existingExports: exports,
            professionalText: { openReport(at: $0) },
            tools: NMRToolCallbacks(
                zoom: { _ in w.tool = .zoom },
                solventReference: { _ in
                    armReference()
                    if w.peakIndex != nil { tutorial.advance(from: .chooseReference, to: .selectSolvent) }
                },
                integral: { _ in
                    w.tool = .integral
                    tutorial.didChooseIntegral()
                },
                markPeaks: { _ in
                    armGroups()
                    if tool == .markPeaks { tutorial.advance(from: .choosePeaks, to: .markPeak) }
                }
            )
        ) { mode in
            if let groups = w.peakWorkspace {
                PeakFileReader(groups: groups) { current in
                    workArea(mode: mode, groups: current)
                }
            } else {
                workArea(mode: mode, groups: nil)
            }
        }
        .teaching(step)
        .overlay(alignment: .bottomTrailing) {
            if step == .complete {
                TutorialFilesView(urls: tutorial.outputs)
                    .studioTourTarget(.result)
                    .padding(22)
            }
        }
        .studioTourOverlay(target: integralRequest == nil && reviewRequest == nil && reportRequest == nil ? step?.target : nil,
                           step: tutorial.stepNumber, total: tutorial.stepCount,
                           chapter: tutorial.currentChapter,
                           canJumpChapters: tutorial.canJumpChapters,
                           title: tutorial.stepTitle,
                           instruction: tutorial.instruction(locale: locale),
                           finish: step == .complete,
                           onSkip: tutorial.canSkip ? {
                               tutorial.skipStep()
                               syncToolForTutorialStep()
                           } : nil,
                           onJumpChapter: tutorial.canJumpChapters ? { targetChapter in
                               tutorial.jump(to: targetChapter)
                               syncToolForTutorialStep()
                           } : nil,
                           onExit: endTutorial)
        .onAppear {
            guard !armedInitialTool else { return }
            armedInitialTool = true
            switch tool {
            case .zoom: w.tool = .zoom
            case .solventReference: armReference()
            case .integral: w.tool = .integral
            case .markPeaks: armGroups()
            }
        }
        .onChange(of: w.peakBinding) { _ in
            if (tool == .markPeaks && w.peakWorkspace == nil)
                || (tool == .solventReference && w.peakIndex == nil) {
                tool = .zoom
                w.tool = .zoom
            }
        }
        .sheet(item: $integralRequest, onDismiss: {
            tutorial.advance(from: .setHydrogens, to: .configureIntegral)
        }) { request in
            QuantitationSheet(initial: request.bounds, limits: request.limits,
                              initialTarget: request.target, teaching: tutorial.step == .setHydrogens) { bounds, target in
                guard validate(request.version), !w.hasDraft,
                      w.selectedAnnotationID == request.markID,
                      let m = w.marks.first(where: { $0.id == request.markID && !$0.isPeak }) else { return }
                if tutorial.step != nil {
                    guard tutorial.step == .setHydrogens, m.id == tutorial.integralID,
                          bounds == request.bounds, target == 3 else { return }
                }
                w.editIntegral(m, bounds: bounds, target: target)
                if w.reference?.markID == m.id, w.reference?.target == 3 {
                    tutorial.advance(from: .setHydrogens, to: .choosePeaks)
                }
            }
            .disabled(w.busy || w.hasDraft)
            .modifier(StudioTutorialSheetGuide(tutorial: tutorial, step: .setHydrogens, endTutorial: endTutorial))
            .studioTheme()
        }
        .sheet(item: $reviewRequest, onDismiss: {
            tutorial.advance(from: .assignPeak, to: .reviewPeaks)
        }) { request in
            if tutorial.step != nil {
                StudioTutorialGroupAssignment(groups: request.workspace, tutorial: tutorial,
                                              workbench: w, document: document)
                    .modifier(StudioTutorialSheetGuide(tutorial: tutorial, step: .assignPeak, endTutorial: endTutorial))
                    .studioTheme()
            } else {
                StudioGroupReview(w: w, groups: request.workspace, document: document)
                    .studioTheme()
            }
        }
        .sheet(item: $reportRequest, onDismiss: { tutorial.advance(from: .exportText, to: .openReport) }) { request in
            NMRTextExportSheet(report: request.draft, teaching: tutorial.step == .exportText,
                               destination: tutorial.outputDirectory?.appendingPathComponent("乙酸乙酯.txt"),
                               didExport: { url, draft in
                guard tutorial.step == .exportText, validate(request.version) else { return }
                w.saveTextReport(draft)
                guard w.textReport == draft else { return }
                tutorial.didWrite(url, from: .exportText, to: .saveProject)
                reportRequest = nil
            }, save: { draft in
                guard validate(request.version) else { return }
                guard !w.hasDraft else {
                    w.error = "请先应用或放弃预览参数，再保存报表草稿。"
                    return
                }
                w.saveTextReport(draft)
                // Also supports a sheet that saves more than once while open.
                request.version = w.annotationVersion
            }, additionalSpectrum: { url, primary, nucleus in
                try await Task.detached(priority: .userInitiated) {
                    try StudioReport.companion(url: url, sampleID: primary,
                                               excluding: primary, nucleus: nucleus)
                }.value
            })
            .modifier(StudioTutorialSheetGuide(tutorial: tutorial, step: .exportText, endTutorial: endTutorial))
            .studioTheme()
        }
        .confirmationDialog(question?.title ?? "", isPresented: Binding(
            get: { question != nil },
            set: { if !$0 { question = nil } }
        ), titleVisibility: .visible, presenting: question) { prompt in
            switch prompt {
            case .reportNucleus(let v):
                Button("¹H NMR") { openReport(at: v, nucleus: .proton) }
                Button("¹³C NMR") { openReport(at: v, nucleus: .carbon13) }
            case .delete(let v, let id, _):
                Button("删除标注", role: .destructive) {
                    guard validate(v), !w.hasDraft, w.selectedAnnotationID == id,
                          let m = w.selectedAnnotation else { return }
                    w.delete(m)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { prompt in
            if case .delete(_, _, let description) = prompt {
                Text(description)
            }
        }
    }

    private func validate(_ v: Version) -> Bool {
        guard document == w.documentRevision, document == v.document else { return false }
        guard w.accepts(v) else {
            w.error = "谱图或标注已变更，请重新执行此操作。"
            return false
        }
        return true
    }

    private func armReference() {
        w.tool = .zoom
        if w.peakIndex == nil {
            tool = .zoom
            w.error = "当前谱图没有可用于溶剂参考的峰索引。"
        }
    }

    private func armGroups() {
        w.tool = .zoom
        if w.peakWorkspace == nil {
            tool = .zoom
            w.error = "当前谱图没有可用于框选峰组的分析轨迹。"
        }
    }

    private func syncToolForTutorialStep() {
        guard let step = tutorial.step else { return }
        switch step {
        case .selectSolvent, .pickReference, .applyReference:
            tool = .solventReference
            armReference()
        case .integrate, .editBoundary, .configureIntegral, .setHydrogens:
            tool = .integral
            w.tool = .integral
        case .markPeak, .reviewPeaks, .assignPeak:
            tool = .markPeaks
            armGroups()
        default:
            tool = .zoom
            w.tool = .zoom
        }
    }

    private func saveDocument() {
        guard tutorial.step != nil else { _ = w.save(); return }
        guard tutorial.step == .saveProject else { return }
        let destination = tutorial.outputDirectory?.appendingPathComponent("乙酸乙酯.nmrstudio")
        if w.save(asNew: true, destination: destination), let url = w.projectURL {
            tutorial.didWrite(url, from: .saveProject, to: .exportCSV)
        }
    }

    private func exportFile(_ kind: String) {
        guard tutorial.step != nil else { w.export(kind); return }
        let expected: StudioTutorial.Step
        let next: StudioTutorial.Step
        switch kind {
        case "csv": (expected, next) = (.exportCSV, .fullForPDF)
        case "pdf": (expected, next) = (.exportPDF, .exportPNG)
        case "png": (expected, next) = (.exportPNG, .complete)
        default: return
        }
        guard tutorial.step == expected else { return }
        let destination = tutorial.outputDirectory?.appendingPathComponent("乙酸乙酯." + kind)
        if let url = w.export(kind, destination: destination) {
            tutorial.didWrite(url, from: expected, to: next)
        }
    }

    private var exports: [NMRPrimaryExportItem<Version>] {
        var items = [
            NMRPrimaryExportItem<Version>(id: "csv", title: "全谱 CSV…") { _ in exportFile("csv") },
            NMRPrimaryExportItem<Version>(id: "range", title: "当前范围 CSV…") { _ in w.export("range") },
            NMRPrimaryExportItem<Version>(id: "pdf", title: "矢量 PDF…") { _ in exportFile("pdf") }
        ]
        // Menu presets only; the encoder's supported widths are unchanged.
        items += [1200, 3600].map { width in
            NMRPrimaryExportItem<Version>(id: "png-\(width)", title: "PNG · \(width) px…") { _ in
                w.pngWidth = width
                exportFile("png")
            }
        }
        return items
    }

    private func openReport(at version: Version, nucleus: NMRReportNucleus? = nil) {
        guard validate(version) else { return }
        var chosen = nucleus
        if chosen == nil, w.dataset.nucleus == .unknown {
            chosen = w.textReport?.spectra.first(where: { $0.id == w.spectrumID })?.nucleus
            if chosen == nil {
                question = .reportNucleus(version)
                return
            }
        }
        do {
            reportRequest = ReportRequest(draft: try w.makeTextReport(nucleus: chosen), version: version)
            tutorial.advance(from: .openReport, to: .exportText)
        } catch {
            w.error = error.localizedDescription
        }
    }

    private func openIntegralSettings(_ mark: Mark, at version: Version) {
        guard validate(version), !w.hasDraft, !mark.isPeak,
              w.selectedAnnotationID == mark.id else { return }
        integralRequest = IntegralRequest(version: version, markID: mark.id,
                                          bounds: w.bounds(mark), limits: w.spectrum.range,
                                          target: w.reference?.markID == mark.id ? w.reference?.target : nil)
    }

    private func confirmDelete(_ mark: Mark, at version: Version) {
        guard validate(version), !w.hasDraft, w.selectedAnnotationID == mark.id else { return }
        var detail = studioMarkBounds(mark, offset: version.offset)
        if !mark.isPeak {
            detail += "。若为参考积分，将取消归一；链接它的峰组需复核。"
        }
        question = .delete(version, mark.id, detail)
    }

    // This is a screen-only copy. Workbench's annotation/export builders and
    // all saved integral records remain untouched when a tool changes.
    private func screenPlot(for mode: NMRSimpleTool) -> PlotState {
        var data = w.plot
        if mode != .integral && !w.showIntegralsOverlay {
            data.bands.removeAll()
            data.bandIDs.removeAll()
            data.bandLabels.removeAll()
            data.selectedBand = nil
            data.selectedBandID = nil
        }
        return data
    }

    private func workArea(mode: NMRSimpleTool, groups: NMRPeakWorkspace?) -> some View {
        let v = w.annotationVersion
        let data = screenPlot(for: mode)
        return Group {
            if mode == .solventReference {
                spectrum(mode: mode, groups: groups, data: data, version: v)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        header(data, at: v)
                        Divider()
                        spectrum(mode: mode, groups: groups, data: data, version: v)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if mode == .integral {
                        Divider()
                        StudioIntegralInspector(w: w, version: v, tutorial: tutorial,
                            configure: { mark in
                                openIntegralSettings(mark, at: v)
                                if integralRequest?.markID == mark.id {
                                    tutorial.advance(from: .configureIntegral, to: .setHydrogens)
                                }
                            },
                            remove: { confirmDelete($0, at: v) })
                    } else if mode == .markPeaks {
                        Divider()
                        peakInspector(groups: groups, at: v)
                    }
                }
            }
        }
        .background(colors.background)
        .dropDestination(for: URL.self) { urls, _ in
            guard tutorial.step == nil, !w.busy, w.documentRevision == document,
                  let url = urls.first(where: \.isFileURL) else { return false }
            dropTargeted = false
            w.requestLoad(url)
            return true
        } isTargeted: { dropTargeted = tutorial.step == nil && $0 }
        .overlay {
            if dropTargeted && !w.busy {
                Rectangle().strokeBorder(colors.accent, lineWidth: 2)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func header(_ data: PlotState, at v: Version) -> some View {
        let effectiveGain = data.gain * data.viewGain
        let hasIntegrals = w.marks.contains { !$0.isPeak }
        return HStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 20, weight: .medium)).foregroundStyle(colors.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(w.dataset.name)
                    .font(.system(size: 20, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .help(w.dataset.name)
                HStack(spacing: 8) {
                    Text(w.dataset.format)
                    if v.offset != 0 {
                        Text(String(format: "偏移 %+.4f ppm", v.offset)).monospacedDigit()
                    }
                    if abs(effectiveGain - 1) > 0.01 {
                        Button {
                            w.resetViewGain()
                        } label: {
                            Text(String(format: "峰高 ×%.2g ↺", effectiveGain))
                                .monospacedDigit()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(colors.selection, in: Capsule())
                                .foregroundStyle(colors.accent)
                        }
                        .buttonStyle(.plain)
                        .disabled(tutorial.step != nil)
                        .help("点击重置垂直峰高为 ×1")
                    }
                }
                .font(.system(size: 14)).foregroundStyle(colors.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if tutorial.step == nil {
                // Undo / Redo quick controls
                HStack(spacing: 3) {
                    Button { w.undo() } label: {
                        Image(systemName: "arrow.uturn.backward").frame(minWidth: 24, minHeight: 26)
                    }
                    .disabled(w.busy || w.hasDraft || !w.journal.canUndo)
                    .help("撤销（⌘Z）")
                    .accessibilityLabel("撤销")

                    Button { w.redo() } label: {
                        Image(systemName: "arrow.uturn.forward").frame(minWidth: 24, minHeight: 26)
                    }
                    .disabled(w.busy || w.hasDraft || !w.journal.canRedo)
                    .help("重做（⇧⌘Z）")
                    .accessibilityLabel("重做")
                }
                .font(.system(size: 14))
                .fixedSize(horizontal: true, vertical: false)

                Divider().frame(height: 20)

                // Y-axis vertical gain controls
                HStack(spacing: 3) {
                    Button { w.adjustViewGain(by: 1.0 / 1.35) } label: {
                        Image(systemName: "arrow.down.to.line.compact").frame(minWidth: 22, minHeight: 26)
                    }
                    .help("降低垂直峰高（向下滚轮 / ⌘↓）")
                    .accessibilityLabel("降低垂直峰高")

                    Button { w.adjustViewGain(by: 1.35) } label: {
                        Image(systemName: "arrow.up.to.line.compact").frame(minWidth: 22, minHeight: 26)
                    }
                    .help("提高垂直峰高以查看弱峰（向上滚轮 / ⌘↑）")
                    .accessibilityLabel("提高垂直峰高")
                }
                .font(.system(size: 14))
                .fixedSize(horizontal: true, vertical: false)

                if tool != .integral && hasIntegrals {
                    Button {
                        w.showIntegralsOverlay.toggle()
                    } label: {
                        Label("积分", systemImage: w.showIntegralsOverlay ? "eye.fill" : "eye")
                            .font(.system(size: 13, weight: .medium))
                            .frame(minHeight: 26)
                    }
                    .tint(w.showIntegralsOverlay ? colors.accent : nil)
                    .help("在当前工具下叠加显示或隐藏积分括线")
                }

                // Stacked Plot button
                Button {
                    w.showStackPanel = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.3.layers.3d")
                        Text(w.overlays.isEmpty ? "叠谱" : "叠谱 \(w.overlays.count)")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .frame(minHeight: 26)
                }
                .tint(!w.overlays.isEmpty ? colors.accent : nil)
                .help("叠谱对比管理（⇧⌘L）")

                Menu {
                    Button("结构式关联归属…") { w.showStructureAssignments = true }
                    Button("DEPT / APT 碳型辅助…") { w.showCarbonEditing = true }
                        .disabled(w.dataset.nucleus != .carbon13 && !w.dataset.preservesEditedSigns)
                    Divider()
                    Button("打开二维谱…") { NMR2DWindowController.openPanel() }
                } label: {
                    Label("分析", systemImage: "atom").font(.system(size: 13, weight: .medium))
                }
                .fixedSize().disabled(w.busy || w.hasDraft)
                .accessibilityIdentifier("studio.analysis")

                // Advanced processing (Deep settings) button
                Button {
                    w.showAdvancedProcessing = true
                } label: {
                    Label("深度设置", systemImage: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .medium))
                        .frame(minHeight: 26)
                }
                .disabled(w.busy)
                .help("深度设置：手动调相、基线与展宽（⌥⌘,）")

                Divider().frame(height: 20)
            }

            HStack(spacing: 4) {
                Button { zoom(by: 0.5, at: v) } label: {
                    Image(systemName: "plus.magnifyingglass").frame(minWidth: 24, minHeight: 26)
                }
                .disabled(tutorial.step != nil)
                .keyboardShortcut("=", modifiers: .command)
                .accessibilityLabel("放大当前范围").help("放大（⌘=）")
                Button { zoom(by: 2, at: v) } label: {
                    Image(systemName: "minus.magnifyingglass").frame(minWidth: 24, minHeight: 26)
                }
                .disabled(w.window == w.spectrum.range)
                .disabled(tutorial.step != nil)
                .keyboardShortcut("-", modifiers: .command)
                .accessibilityLabel("缩小当前范围").help("缩小（⌘−）")
                Button {
                    guard w.accepts(v) else { return }
                    w.window = w.spectrum.range
                    if tutorial.step == .restoreFull {
                        tool = .zoom
                        w.tool = .zoom
                        tutorial.advance(from: .restoreFull, to: .zoom)
                    } else if tutorial.step == .fullForPDF {
                        tutorial.advance(from: .fullForPDF, to: .exportPDF)
                    }
                } label: {
                    Text("全谱").frame(minHeight: 26)
                }
                .disabled(tutorial.step == nil ? w.window == w.spectrum.range :
                            !(tutorial.step == .restoreFull || tutorial.step == .fullForPDF))
                .studioTourTarget(tutorial.step == .restoreFull || tutorial.step == .fullForPDF ? .fullSpectrum : nil)
                .keyboardShortcut("0", modifiers: .command)
                .help("恢复全谱（⌘0 或双击画布）")
            }
            .font(.system(size: 15))
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(colors.background)
    }

    private func peakInspector(groups: NMRPeakWorkspace?, at v: Version) -> some View {
        let peakGroups = groups?.file.groups ?? []
        let count = groups?.file.groups.count ?? w.unmountedGroupCount
        let legacy = w.marks.filter(\.isPeak)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("标峰").font(.system(size: 22, weight: .semibold))
                    Spacer()
                    Text("\(count) 个峰组").font(.system(size: 15)).foregroundStyle(colors.secondary)
                }

                if peakGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "scope")
                            .font(.system(size: 28))
                            .foregroundStyle(colors.accent)
                        Text("在谱图上框选 ppm 与强度范围，可连续添加峰组。")
                            .fixedSize(horizontal: false, vertical: true)
                        Text("框选完成后可在此直接查看峰组列表，或打开详情弹窗关联积分与赋氢。")
                            .font(.system(size: 14))
                            .foregroundStyle(colors.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 12)
                } else {
                    VStack(spacing: 8) {
                        ForEach(Array(peakGroups.enumerated()), id: \.element.id) { idx, group in
                            let selected = groups?.selection == group.id
                            let shift = (group.approval?.rawShift ?? group.analysis.suggestedShift).shifted(by: v.offset)
                            let shiftText: String = {
                                switch shift {
                                case .point(let x): return String(format: "%.2f ppm", x)
                                case .range(let r): return String(format: "%.2f–%.2f ppm", r.high, r.low)
                                }
                            }()
                            let mult = (group.approval?.multiplicity ?? group.analysis.suggestedMultiplicity).rawValue
                            let js = group.approval?.jsHz ?? group.analysis.computedJsHz.map(\.value)
                            let jSummary = js.isEmpty ? "" : " · J = " + js.map { String(format: "%.1f", $0) }.joined(separator: ", ") + " Hz"
                            let hSummary = group.assignedH.map { " · \($0)H" } ?? ""
                            let stale = groups?.why(group) != nil
                            let badgeText = stale ? "待复核" : (group.included ? "已纳入" : (group.approval == nil ? "待确认" : "已确认"))

                            Button {
                                groups?.selection = group.id
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("#\(idx + 1)  \(shiftText)")
                                            .font(.system(size: 15, weight: .semibold))
                                            .monospacedDigit()
                                        Spacer()
                                        Text(badgeText)
                                            .font(.system(size: 12, weight: .medium))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(group.included ? colors.selection : colors.panel, in: Capsule())
                                            .foregroundStyle(group.included ? colors.accent : colors.secondary)
                                    }
                                    Text("\(mult)\(jSummary)\(hSummary)")
                                        .font(.system(size: 14))
                                        .foregroundStyle(colors.secondary)
                                        .lineLimit(1)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected ? colors.selection : colors.raised.opacity(0.6))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(selected ? colors.accent : colors.border.opacity(0.6), lineWidth: 1)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(tutorial.step != nil)
                        }
                    }
                }

                Button {
                    guard validate(v), let groups, w.peakWorkspace === groups else { return }
                    reviewRequest = ReviewRequest(workspace: groups)
                    tutorial.advance(from: .reviewPeaks, to: .assignPeak)
                } label: {
                    Label(groups != nil || count == 0 ? "审阅与赋氢（\(count)）…" : "已保留 \(count) 个峰组",
                          systemImage: "list.bullet.rectangle")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .tint(colors.accent)
                .foregroundStyle((groups == nil || count == 0 || (tutorial.step != nil && tutorial.step != .reviewPeaks)) ? colors.secondary : (colorScheme == .dark ? colors.background : Color.white))
                .disabled(groups == nil || count == 0 || (tutorial.step != nil && tutorial.step != .reviewPeaks))
                .accessibilityIdentifier("tutorial.reviewPeaks")
                .studioTourTarget(tutorial.step == .reviewPeaks ? .reviewButton : nil)
                .keyboardShortcut("g", modifiers: [.command, .option])
                .help("审阅分量、链接与赋氢")

                if !legacy.isEmpty {
                    Divider()
                    DisclosureGroup("兼容旧峰标（\(legacy.count)）") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("所选旧峰标", selection: Binding<UUID?>(
                                get: { w.selectedAnnotation.flatMap { $0.isPeak ? $0.id : nil } },
                                set: { w.pickAnnotation($0, at: v) }
                            )) {
                                Text("选择旧峰标…").tag(nil as UUID?)
                                ForEach(legacy) { mark in
                                    Text(studioMarkBounds(mark, offset: v.offset)).tag(Optional(mark.id))
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("选择旧峰标")

                            if let mark = w.selectedAnnotation, mark.isPeak {
                                Text("位置 ppm").foregroundStyle(colors.secondary)
                                Text(String(format: "%.4f", w.bounds(mark).lowerBound))
                                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                                    .textSelection(.enabled)
                                Button(role: .destructive) {
                                    confirmDelete(mark, at: v)
                                } label: {
                                    Label("删除旧峰标…", systemImage: "trash")
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                }
                                .disabled(w.hasDraft)
                                .keyboardShortcut(.delete, modifiers: .command)
                            }
                        }
                        .padding(.top, 8)
                    }
                    .font(.system(size: 15, weight: .medium))
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 17))
        .foregroundStyle(colors.text)
        .controlSize(.large)
        .frame(width: StudioColors.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(colors.panel)
    }

    private func zoom(by factor: Double, at v: Version) {
        guard w.accepts(v) else { return }
        let limits = w.spectrum.range
        let old = w.window
        let width = old.upperBound - old.lowerBound
        let total = limits.upperBound - limits.lowerBound
        let next = min(total, width * factor)
        if next >= total { w.window = limits; return }
        let lo = max(limits.lowerBound, min(limits.upperBound - next, old.lowerBound + (width - next) / 2))
        let hi = min(limits.upperBound, lo + next)
        guard lo < hi, w.spectrum.nearest(lo) != w.spectrum.nearest(hi) else { return }
        w.window = lo...hi
    }

    private var referenceNucleusControls: AnyView {
        if w.dataset.nucleus == .unknown {
            return AnyView(
                Picker("参考核种", selection: $referenceNucleus) {
                    Text("¹H").tag(NMRNucleus.proton)
                    Text("¹³C").tag(NMRNucleus.carbon13)
                }
                .pickerStyle(.segmented)
                .font(.system(size: 17))
                .accessibilityLabel("参考核种")
            )
        }
        return AnyView(
            Text(w.dataset.nucleus == .proton ? "核种 · ¹H" : "核种 · ¹³C")
                .font(.system(size: 17, weight: .medium))
        )
    }

    @ViewBuilder
    private func spectrum(mode: NMRSimpleTool, groups: NMRPeakWorkspace?,
                          data: PlotState, version v: Version) -> some View {
        let chart = graph(mode: mode, groups: groups, data: data, version: v)
        if mode == .solventReference, let index = w.peakIndex {
            let nucleus = w.dataset.nucleus == .unknown ? referenceNucleus : w.dataset.nucleus
            let practicePeak: (ppm: Double, ordinate: Double)? = {
                guard tutorial.step == .pickReference else { return nil }
                let candidates = data.spectrum.nearest(7.32)...data.spectrum.nearest(7.28)
                guard let i = candidates.max(by: { data.spectrum.real[$0] < data.spectrum.real[$1] }) else { return nil }
                return (data.spectrum.ppm[i] - v.offset, data.spectrum.real[i])
            }()
            NMRReferencePicker(
                isReferencing: Binding(get: { tool == .solventReference }, set: { active in
                    // A successful reference edit itself advances the transaction.
                    if !active, w.documentRevision == document, w.peakBinding == v.binding {
                        tool = .zoom
                        w.tool = .zoom
                    }
                }),
                scope: w.referenceScope(nucleus: nucleus), index: index,
                targets: StudioReferences.targets, undoableID: w.undoableReferenceID,
                edits: NREditActions(commit: { edit in
                    guard w.accepts(v) else { throw NMRError("参考工作区已变更，请重新点选。") }
                    try w.applyReference(edit)
                    tutorial.advance(from: .applyReference, to: .zoom)
                }, undo: { scope, id in
                    guard w.accepts(v) else { throw NMRError("参考记录已变更。") }
                    try w.undoReference(scope, id: id)
                }),
                nucleusControls: referenceNucleusControls,
                plotHeader: AnyView(header(data, at: v)),
                tutorial: tutorial, tutorialPeak: practicePeak,
                map: { size in
                    PlotGeometry(field: PlotGeometry.field(size: size), ordinate: data.ordinateSpan)
                        .referenceMap(height: size.height, window: data.window,
                                      offset: v.offset, gain: data.gain)
                },
                plot: { chart }
            )
        } else {
            chart
        }
    }

    private func graph(mode: NMRSimpleTool, groups: NMRPeakWorkspace?,
                       data: PlotState, version v: Version) -> some View {
        let key = InteractionID(version: v, appliedWindow: w.window, mode: mode,
                                integralRevision: w.integralInteractionRevision)
        let current: () -> Bool = {
            w.accepts(v) && w.window == key.appliedWindow && tool == mode &&
                w.integralInteractionRevision == key.integralRevision
        }

        let commit: ((NMRRawBox, Bool) throws -> Void)?
        if mode == .markPeaks, let groups {
            commit = { box, clipped in
                guard current(), w.peakWorkspace === groups else { throw NMRError("谱图已改变，请重新框选。") }
                // Plot's mapping already returned ORIGINAL ppm and raw intensity.
                if tutorial.step != nil {
                    guard tutorial.step == .markPeak, let mark = w.selectedAnnotation,
                          tutorial.integralID == mark.id else { return }
                    let expected = tutorial.signal
                    let bounds = w.bounds(mark)
                    let expectedLines = expected.multiplicity == .s ? 1 : (expected.multiplicity == .t ? 3 : 4)
                    do {
                        try groups.commit(box, clipped: clipped) { analysis in
                            let measuredCenter = analysis.midExtremaPPM.value + v.offset
                            guard analysis.components.count == expectedLines,
                                  abs(measuredCenter - expected.center) < 0.04,
                                  analysis.components.allSatisfy({ $0.signedHeight > 0 && bounds.contains($0.ppm + v.offset) }) else {
                                throw NMRProblem("框选须覆盖目标峰组的全部谱线。")
                            }
                        }
                    } catch {
                        tutorial.retry("请从最高峰顶的左上方斜拖至右侧虚线、略高于基线的位置，框入全部 \(expectedLines) 条谱线。")
                        return
                    }
                    tutorial.advance(from: .markPeak, to: .reviewPeaks)
                } else {
                    try groups.commit(box, clipped: clipped)
                }
                w.status = "已添加峰组 · 可继续标峰或审阅"
            }
        } else {
            commit = nil
        }

        let resize: ((UUID) -> PlotIntegralEdit?)?
        if mode == .integral && tutorial.step == nil {
            resize = { id in
                guard !w.hasDraft else { return nil }
                return w.beginIntegralEdit(id, at: v, isCurrent: current)
            }
        } else {
            resize = nil
        }

        return Plot(data: data, tool: mode == .integral ? .integral : .zoom, select: { action, region in
            guard current() else { return }
            if mode == .zoom, action == .zoom {
                // Workbench.select(.zoom) expects displayed coordinates.
                guard tutorial.acceptsDrag(mode, region: region) else { return }
                let previous = w.window
                w.select(.zoom, region: region)
                if w.window != previous { tutorial.didZoom() }
            } else if mode == .integral, action == .integral, !w.hasDraft {
                // The legacy integral action takes applied-axis coordinates and
                // subtracts applied.offset when storing the new Mark.
                guard tutorial.acceptsDrag(mode, region: region) else { return }
                let delta = v.offset - w.applied.offset
                let appliedRegion = (region.lowerBound - delta)...(region.upperBound - delta)
                let n = w.marks.count
                w.select(.integral, region: appliedRegion)
                if w.marks.count > n, let mark = w.marks.last {
                    w.pickAnnotation(mark.id, at: w.annotationVersion)
                    tutorial.didCreateIntegral(mark.id, upper: appliedRegion.upperBound)
                }
            }
        }, peakBox: commit, rawOffset: v.offset, axisID: v.trace,
            reportProblem: { message in if w.accepts(v) { w.error = message } },
            onIntegralSelection: { id in
                guard tutorial.step == nil, mode == .integral, current(),
                      w.marks.contains(where: { $0.id == id && !$0.isPeak }) else { return }
                w.pickAnnotation(id, at: v)
            }, integralEditing: resize,
            onGainChange: tutorial.step == nil ? { factor in w.adjustViewGain(by: factor) } : nil,
            onPan: tutorial.step == nil ? { fraction in w.panWindow(byFraction: fraction) } : nil,
            onZoom: tutorial.step == nil ? { factor, anchor in w.zoomWindow(by: factor, around: anchor) } : nil,
            onResetZoom: tutorial.step == nil ? { if w.accepts(v) { w.window = w.spectrum.range } } : nil,
            onResetGain: tutorial.step == nil ? { w.resetViewGain() } : nil,
            onAddOverlay: tutorial.step == nil ? { w.openOverlayPanel() } : nil)
        // Don't finish an AppKit drag on a new axis, file revision or tool.
        // A change of selection alone does not replace the NSView.
        .id(key)
        .overlay {
            if let step = tutorial.step, let guide = tutorial.guide {
                StudioTutorialPlotGuide(step: step, guide: guide, data: data)
            }
        }
        .accessibilityLabel("一维核磁谱图")
        .accessibilityValue(Text(String(format: "%.5f 至 %.5f ppm", data.window.upperBound, data.window.lowerBound)))
        .accessibilityHint(Text(mode.hint))
    }
}
