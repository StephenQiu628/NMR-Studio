import Foundation
import SwiftUI

@MainActor
final class StudioTutorial: ObservableObject {
    enum Signal: CaseIterable {
        case acetyl, methylene, terminalMethyl

        var center: Double {
            switch self { case .acetyl: return 2.05; case .methylene: return 4.12; case .terminalMethyl: return 1.26 }
        }
        var hydrogens: Int { self == .methylene ? 2 : 3 }
        var multiplicity: NativeNMRPeakMultiplicity {
            switch self { case .acetyl: return .s; case .methylene: return .q; case .terminalMethyl: return .t }
        }
        var label: String {
            switch self {
            case .acetyl: return "乙酰基 CH₃ 单峰"
            case .methylene: return "OCH₂ 四重峰"
            case .terminalMethyl: return "末端 CH₃ 三重峰"
            }
        }
    }

    enum Step: Int, CaseIterable {
        case openPractice = 1, chooseReference, selectSolvent, pickReference, applyReference
        case zoom, chooseIntegral, integrate, editBoundary, configureIntegral, setHydrogens
        case choosePeaks, markPeak, reviewPeaks, assignPeak, restoreFull
        case openReport, exportText, saveProject, exportCSV, fullForPDF, exportPDF, exportPNG, complete

        var target: StudioTourTarget {
            switch self {
            case .openPractice: return .openPractice
            case .chooseReference: return .referenceTool
            case .selectSolvent: return .solventSelection
            case .pickReference: return .referencePlot
            case .applyReference: return .referenceApply
            case .zoom: return .zoomPlot
            case .chooseIntegral: return .integralTool
            case .integrate: return .integralPlot
            case .editBoundary: return .boundaryEditor
            case .configureIntegral: return .referenceSettings
            case .setHydrogens: return .hydrogenForm
            case .choosePeaks: return .peakTool
            case .markPeak: return .peakPlot
            case .reviewPeaks: return .reviewButton
            case .assignPeak: return .assignmentForm
            case .restoreFull, .fullForPDF: return .fullSpectrum
            case .openReport: return .reportTool
            case .exportText: return .textConfirmation
            case .saveProject: return .saveTool
            case .exportCSV, .exportPDF, .exportPNG: return .exportTool
            case .complete: return .result
            }
        }
    }

    static let inactive = StudioTutorial(step: nil)
    @Published private(set) var step: Step?
    @Published private(set) var signal = Signal.acetyl
    @Published private(set) var retryHint: String?
    @Published private(set) var outputs: [URL] = []
    private(set) var requestedLeft = 2.20
    private(set) var integralID: UUID?
    let outputDirectory: URL?

    init(step: Step? = .openPractice, outputDirectory: URL? = nil) {
        self.step = step
        self.outputDirectory = outputDirectory
    }

    private static let prepare: [Step] = [.openPractice, .chooseReference, .selectSolvent, .pickReference, .applyReference]
    private static let measure: [Step] = [.zoom, .chooseIntegral, .integrate]
    private static let normalize: [Step] = [.editBoundary, .configureIntegral, .setHydrogens]
    private static let assign: [Step] = [.choosePeaks, .markPeak, .reviewPeaks, .assignPeak]
    private static let finish: [Step] = [.openReport, .exportText, .saveProject, .exportCSV, .fullForPDF, .exportPDF, .exportPNG, .complete]

    // The same tools are visited for each chemically distinct signal.
    private static let itinerary: [(Step, Signal)] = {
        var visits = prepare.map { ($0, Signal.acetyl) }
        for signal in Signal.allCases {
            let steps = (signal == .acetyl ? [] : [Step.restoreFull]) + measure
                + (signal == .acetyl ? normalize : []) + assign
            visits += steps.map { ($0, signal) }
        }
        return visits + finish.map { ($0, Signal.terminalMethyl) }
    }()
    enum Chapter: Int, CaseIterable, Identifiable {
        case calibrate = 1, integrate, peaks, export

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .calibrate: return "1. 定标"
            case .integrate: return "2. 积分"
            case .peaks: return "3. 标峰"
            case .export: return "4. 导出"
            }
        }
        var entryStep: (Step, Signal) {
            switch self {
            case .calibrate: return (.chooseReference, .acetyl)
            case .integrate: return (.zoom, .acetyl)
            case .peaks: return (.choosePeaks, .acetyl)
            case .export: return (.openReport, .terminalMethyl)
            }
        }
    }

    var currentChapter: Chapter {
        guard let step else { return .calibrate }
        switch step {
        case .openPractice, .chooseReference, .selectSolvent, .pickReference, .applyReference:
            return .calibrate
        case .restoreFull, .zoom, .chooseIntegral, .integrate, .editBoundary, .configureIntegral, .setHydrogens:
            return .integrate
        case .choosePeaks, .markPeak, .reviewPeaks, .assignPeak:
            return .peaks
        case .openReport, .exportText, .saveProject, .exportCSV, .fullForPDF, .exportPDF, .exportPNG, .complete:
            return .export
        }
    }

    var canSkip: Bool {
        guard let step else { return false }
        return step != .openPractice && step != .complete
    }

    var canJumpChapters: Bool {
        guard let step else { return false }
        return step != .openPractice && step != .complete
    }

    func skipStep() {
        guard canSkip, let current = step,
              let idx = Self.itinerary.firstIndex(where: { $0.0 == current && $0.1 == signal }),
              idx + 1 < Self.itinerary.count else { return }
        let next = Self.itinerary[idx + 1]
        retryHint = nil
        if next.1 != signal { integralID = nil }
        signal = next.1
        step = next.0
    }

    func jump(to chapter: Chapter) {
        guard canJumpChapters else { return }
        let entry = chapter.entryStep
        retryHint = nil
        if entry.1 != signal { integralID = nil }
        signal = entry.1
        step = entry.0
    }

    var stepNumber: Int {
        (Self.itinerary.firstIndex { $0.0 == step && $0.1 == signal } ?? 0) + 1
    }
    var stepCount: Int { Self.itinerary.count }

    var stepTitle: String {
        switch step {
        case .openPractice: return "打开教学用 Bruker FID"
        case .chooseReference: return "开始化学位移定标"
        case .selectSolvent: return "选择氘代氯仿"
        case .pickReference: return "点取残余氯仿峰"
        case .applyReference: return "将参考峰校正到 7.26 ppm"
        case .restoreFull: return "回到全谱，寻找\(signal.label)"
        case .zoom: return "放大 \(String(format: "%.2f", signal.center)) ppm 峰区"
        case .chooseIntegral: return "切换到积分工具"
        case .integrate: return "对\(signal.label)积分"
        case .editBoundary: return "输入精确积分边界"
        case .configureIntegral: return "打开积分参考设置"
        case .setHydrogens: return "以乙酰基的 3 个氢归一化"
        case .choosePeaks: return "切换到标峰工具"
        case .markPeak: return "框选\(signal.label)的谱线"
        case .reviewPeaks: return "审阅刚标出的峰组"
        case .assignPeak: return "关联积分并确认 \(signal.hydrogens)H"
        case .openReport: return "生成专业 TXT"
        case .exportText: return "核对三组信号并导出 TXT"
        case .saveProject: return "保存可继续编辑的工程"
        case .exportCSV: return "导出全谱数值"
        case .fullForPDF: return "恢复全谱以导出谱图"
        case .exportPDF: return "导出矢量 PDF"
        case .exportPNG: return "导出可直接插图的 PNG"
        case .complete: return "已完成乙酸乙酯氢谱分析"
        case nil: return ""
        }
    }

    func instruction(locale: Locale) -> String {
        if let retryHint { return retryHint }
        switch step {
        case .openPractice: return "点击「打开」，选择「乙酸乙酯 · 教学 FID」。软件会读取练习数据并自动处理；你的原工程保留在后台。"
        case .chooseReference: return "这张模拟氢谱带有小幅位移偏差。点击「溶剂参考」，用已知的溶剂峰校正横轴。"
        case .selectSolvent: return "在「参考溶剂」中选择 CDCl₃。用其中残余 CHCl₃ 的氢信号作为 7.26 ppm 参考。"
        case .pickReference: return "点击高亮区域内约 7.30 ppm 的溶剂峰。峰顶吸附会记录实测位置。"
        case .applyReference: return "核对实测约 7.30、目标 7.26 ppm，点击「应用定标」。整条谱的位移将一起校正。"
        case .restoreFull: return "上一组已纳入报告。点击「全谱」，在完整的化学位移轴上定位下一组信号。"
        case .zoom: return "从一条虚线横向拖到另一条，放大\(signal.label)和两侧基线。"
        case .chooseIntegral: return "点击「积分」。接下来将沿横轴选定完整的峰区。"
        case .integrate:
            return signal == .acetyl ? "沿两条虚线拖过完整单峰，松手后查看右侧积分面积。" : "横向拖过两条虚线之间的整组谱线。与已知的 3H 参考相比，这组信号的相对积分应接近 \(signal.hydrogens)。"
        case .editBoundary:
            return "将左边界改为 \(String(format: "%.2f", locale: locale, requestedLeft)) ppm，按回车或点击「应用边界」。"
        case .configureIntegral: return "右侧选中的是乙酰基 CH₃ 的单峰积分。点击「参考设置」，用这个已知氢数的峰来定量。"
        case .setHydrogens: return "勾选「将本积分设为定量参照」，把参考值输入为 3，然后保存。其余积分将按同一比例换算。"
        case .choosePeaks: return "点击「标峰」，用二维矩形记录这组信号的峰位和裂分。"
        case .markPeak: return "从峰顶上方的空白处斜向拖到另一侧基线附近，把\(signal.label)的全部峰顶框入矩形。"
        case .reviewPeaks: return "点击「审阅峰组」，核对刚刚框选的位移、谱线数和积分归属。"
        case .assignPeak: return "点击「关联所选积分」，核对裂分 \(signal.multiplicity.rawValue)，输入 \(signal.hydrogens) 个氢，并确认纳入 TXT。"
        case .openReport: return "三组信号均已审阅。点击「专业 TXT」生成含位移、裂分和氢数的文字报告。"
        case .exportText: return "核对溶剂、观测频率及三组信号的氢数（2H、3H、3H）。点击「确认并导出…」，选择保存位置。"
        case .saveProject: return "点击「保存」，选择 .nmrstudio 文件的位置。工程将保留定标、积分、峰组归属和本次报告。"
        case .exportCSV: return "点击「导出」，选择「全谱 CSV…」并保存。CSV 记录可供后续作图的校正后位移和强度。"
        case .fullForPDF: return "PDF 使用当前显示范围。点击「全谱」，让三组样品信号都出现在导出的图中。"
        case .exportPDF: return "点击「导出」，选择「矢量 PDF…」并保存。"
        case .exportPNG: return "点击「导出」，选择「PNG · 1200 px…」并保存。可将这张图直接插入文档或演示稿。"
        case .complete: return "五份文件均已写入磁盘。点击文件可在访达中定位，点击「完成教学」回到原工程。"
        case nil: return ""
        }
    }

    var guide: ClosedRange<Double>? {
        let center = signal.center
        switch step {
        case .zoom: return (center - 0.55)...(center + 0.55)
        case .integrate: return (center - 0.10)...(center + 0.10)
        case .markPeak: return (center - 0.07)...(center + 0.07)
        default: return nil
        }
    }

    func retry(_ hint: String) { retryHint = hint }
    func advance(from expected: Step, to next: Step) {
        guard step == expected else { return }
        retryHint = nil
        step = next
    }
    func acceptsDrag(_ mode: NMRSimpleTool, region: ClosedRange<Double>) -> Bool {
        guard let step else { return true }
        let center = signal.center
        switch (step, mode) {
        case (.zoom, .zoom):
            guard region.lowerBound <= center - 0.10, region.upperBound >= center + 0.12,
                  region.upperBound - region.lowerBound < 3 else {
                retry("请从一侧虚线拖到另一侧，将整组谱线和两侧基线都包含在选区内。")
                return false
            }
        case (.integrate, .integral):
            guard region.lowerBound <= center - 0.045, region.upperBound >= center + 0.045,
                  region.lowerBound > center - 0.32, region.upperBound < center + 0.32 else {
                retry("请沿虚线覆盖完整峰组，两侧均留少量基线。")
                return false
            }
        default: return false
        }
        return true
    }
    func didZoom() { advance(from: .zoom, to: .chooseIntegral) }
    func didChooseIntegral() { advance(from: .chooseIntegral, to: .integrate) }
    func didCreateIntegral(_ id: UUID, upper: Double) {
        guard step == .integrate else { return }
        integralID = id
        requestedLeft = abs(upper - 2.20) < 0.005 ? 2.25 : 2.20
        advance(from: .integrate, to: signal == .acetyl ? .editBoundary : .choosePeaks)
    }
    func acceptsBoundary(_ value: Double, id: UUID) -> Bool {
        step == nil || (step == .editBoundary && integralID == id && abs(value - requestedLeft) < 0.000_001)
    }
    func didApplyBoundary(_ mark: Mark, bounds: ClosedRange<Double>) {
        guard acceptsBoundary(bounds.upperBound, id: mark.id) else { return }
        advance(from: .editBoundary, to: .configureIntegral)
    }
    func didAssignPeak() {
        guard step == .assignPeak else { return }
        switch signal {
        case .acetyl: signal = .methylene
        case .methylene: signal = .terminalMethyl
        case .terminalMethyl:
            advance(from: .assignPeak, to: .openReport)
            return
        }
        integralID = nil
        advance(from: .assignPeak, to: .restoreFull)
    }
    func didWrite(_ url: URL, from expected: Step, to next: Step) {
        guard step == expected else { return }
        outputs.append(url)
        advance(from: expected, to: next)
    }
}
