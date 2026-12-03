import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CarbonEditingSettings: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
        case unspecified, dept45, dept90, dept135, apt
        var id: Self { self }
        var title: String {
            switch self {
            case .unspecified: return "未确认实验"
            case .dept45: return "DEPT-45"
            case .dept90: return "DEPT-90"
            case .dept135: return "DEPT-135"
            case .apt: return "APT"
            }
        }
    }
    var mode: Mode = .unspecified
    var invertConvention = false
    var phaseConfirmed = false
    func validate() throws {} // Enum decoding rejects unknown modes; remaining fields are Boolean.

    static func inferred(from pulseProgram: String?) -> Self {
        let p = (pulseProgram ?? "").lowercased()
        let mode: Mode
        if p.contains("dept") {
            if p.contains("135") { mode = .dept135 }
            else if p.contains("90") { mode = .dept90 }
            else if p.contains("45") { mode = .dept45 }
            else { mode = .unspecified }
        } else if p.contains("apt") || p.contains("jmod") { mode = .apt }
        else { mode = .unspecified }
        return Self(mode: mode)
    }

    func candidate(for intensity: Double) -> String {
        guard phaseConfirmed, mode != .unspecified else { return "待确认实验与相位" }
        guard intensity.isFinite, intensity != 0 else { return "无可判定信号" }
        let positive = (intensity > 0) != invertConvention
        switch mode {
        case .unspecified: return "待确认实验"
        case .dept45: return positive ? "CH / CH₂ / CH₃" : "检查相位或伪峰"
        case .dept90: return positive ? "CH" : "检查相位或伪峰"
        case .dept135: return positive ? "CH / CH₃" : "CH₂"
        case .apt: return positive ? "CH / CH₃" : "C / CH₂"
        }
    }
}

@MainActor
struct CarbonEditingSheet: View {
    @ObservedObject var w: Workbench
    @Environment(\.dismiss) private var dismiss
    @State private var exportError: String?
    private var settings: Binding<CarbonEditingSettings> {
        Binding(get: { w.carbonEditing }, set: { w.setCarbonEditing($0) })
    }
    private var peaks: [StructurePeakReference] { w.availableCarbonPeaks }
    private func intensity(_ peak: StructurePeakReference) -> Double {
        w.spectrum.real[w.spectrum.nearest(peak.xPPM)]
    }
    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = w.dataset.name + "-carbon-editing.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["peak,ppm,signed_intensity,experiment,phase_confirmed,inverted_convention,candidate"]
        for peak in peaks {
            let value = intensity(peak)
            lines.append([quote(peak.label), String(peak.xPPM), String(value), quote(w.carbonEditing.mode.title),
                          String(w.carbonEditing.phaseConfirmed), String(w.carbonEditing.invertConvention),
                          quote(w.carbonEditing.candidate(for: value))].joined(separator: ","))
        }
        do { try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8) }
        catch { exportError = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("DEPT / APT 碳型辅助").font(.title2.bold())
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("DEPT 是一维编辑碳谱。这里只依据已标峰的正负相位提供候选，不会从普通 ¹³C 谱推断 DEPT 结果。")
                .font(.callout).foregroundStyle(.secondary)
            Text("采集脉冲程序：\(w.dataset.pulseProgram ?? "未提供") · \(w.dataset.experimentKind.title)")
                .textSelection(.enabled)
            Picker("实验类型", selection: settings.mode) {
                ForEach(CarbonEditingSettings.Mode.allCases) { Text($0.title).tag($0) }
            }.accessibilityIdentifier("carbon.mode")
            Text("默认相位约定：DEPT-135 中 CH / CH₃ 为正、CH₂ 为负；APT 中 CH / CH₃ 与 C / CH₂ 反相。APT 的绝对正负随处理设置而变，请用已知信号核对。")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("反转上述正负约定", isOn: settings.invertConvention)
            Toggle("我已核对采集实验和相位约定", isOn: settings.phaseConfirmed)
                .disabled(w.carbonEditing.mode == .unspecified)
            if !w.dataset.preservesEditedSigns {
                Text("当前元数据未识别为 DEPT/APT；只有确认这是对应实验的导出谱后，才应启用碳型判断。")
                    .font(.callout).foregroundStyle(.orange)
            }
            Divider()
            HStack {
                Text("标峰").frame(width: 160, alignment: .leading)
                Text("δ / ppm").frame(width: 100, alignment: .trailing)
                Text("相位").frame(width: 55)
                Text("候选碳型")
            }.font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(peaks) { peak in
                        let value = intensity(peak)
                        HStack {
                            Text(peak.label).lineLimit(1).frame(width: 160, alignment: .leading)
                            Text(peak.xPPM, format: .number.precision(.fractionLength(3)))
                                .monospacedDigit().frame(width: 100, alignment: .trailing)
                            Text(value > 0 ? "+" : value < 0 ? "−" : "0").frame(width: 55)
                            Text(w.carbonEditing.candidate(for: value))
                        }
                    }
                    if peaks.isEmpty { Text("先在主谱图中标峰，再回到此面板。").foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("重叠信号、伪峰和不正确的相位会影响判断；DEPT 中未出现的信号不能单凭缺失证明是季碳。")
                .font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("导出碳型表 CSV…", action: exportCSV).disabled(peaks.isEmpty) }
        }
        .padding(24).frame(width: 760, height: 590)
        .alert("导出未完成", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("确定") { exportError = nil }
        } message: { Text(exportError ?? "") }
    }
}
