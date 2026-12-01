import SwiftUI

@MainActor
struct StudioAdvancedProcessingSheet: View {
    @ObservedObject var w: Workbench
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var livePreview = true

    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("深度设置").font(.system(size: 22, weight: .semibold))
                    Text("手动微调相位、基线与傅里叶变换参数；应用后可按 ⌘Z 撤销。")
                        .font(.system(size: 14)).foregroundStyle(colors.secondary)
                }
                Spacer()
                Button("关闭") {
                    if w.hasDraft {
                        w.settings = w.applied
                        w.cancelPreview()
                    }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Quick automatic actions
                    VStack(alignment: .leading, spacing: 10) {
                        Text("自动处理").font(.system(size: 16, weight: .semibold))
                        HStack(spacing: 10) {
                            Button {
                                w.quickPhase()
                            } label: {
                                Label("自动调相", systemImage: "waveform.path.ecg")
                                    .frame(maxWidth: .infinity, minHeight: 34)
                            }
                            .disabled(!w.complex || w.busy)

                            Button {
                                w.correctBaseline()
                            } label: {
                                Label("重新基线", systemImage: "line.horizontal.3.decrease")
                                    .frame(maxWidth: .infinity, minHeight: 34)
                            }
                            .disabled(w.busy)

                            Button {
                                w.quickProcess()
                            } label: {
                                Label("相位＋基线", systemImage: "wand.and.stars")
                                    .frame(maxWidth: .infinity, minHeight: 34)
                            }
                            .disabled(!w.complex || w.busy)
                        }
                        .buttonStyle(.bordered)
                    }

                    Divider()

                    // Manual phase correction
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("手动相位微调").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            if w.complex {
                                Toggle("实时预览", isOn: $livePreview)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .onChange(of: livePreview) { on in
                                        w.refreshPreview(enabled: on)
                                    }
                            }
                        }

                        if !w.complex {
                            Text("当前为纯实部谱图（无虚部 1i 或 FID），不支持相位调整。")
                                .font(.system(size: 14)).foregroundStyle(colors.secondary)
                        } else {
                            phaseRow(title: "零阶相位 P0", value: $w.settings.p0, range: -180...180)
                            phaseRow(title: "一阶相位 P1", value: $w.settings.p1, range: -360...360)
                        }
                    }

                    Divider()

                    // Baseline policy
                    VStack(alignment: .leading, spacing: 10) {
                        Text("基线校正策略").font(.system(size: 16, weight: .semibold))
                        Picker("基线校正策略", selection: $w.settings.options.baseline) {
                            Text("保守自动基线").tag(NMRBaselinePolicy.automatic)
                            Text("端点直线").tag(NMRBaselinePolicy.legacyEndpoints)
                            Text("关闭基线").tag(NMRBaselinePolicy.off)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }

                    if w.raw {
                        Divider()
                        VStack(alignment: .leading, spacing: 12) {
                            Text("FID 变换参数").font(.system(size: 16, weight: .semibold))
                            HStack(spacing: 12) {
                                Text("指数展宽 LB (Hz)").frame(width: 140, alignment: .leading)
                                Slider(value: Binding(
                                    get: { min(10.0, max(0.0, w.settings.lb)) },
                                    set: { w.settings.lb = ($0 * 20).rounded() / 20 }
                                ), in: 0...10)
                                TextField("Hz", value: $w.settings.lb, format: .number.precision(.fractionLength(0...2)))
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 72)
                                    .monospacedDigit()
                            }
                            HStack(spacing: 12) {
                                Text("零填充倍数").frame(width: 140, alignment: .leading)
                                Picker("零填充", selection: $w.settings.fill) {
                                    Text("1×").tag(1)
                                    Text("2×").tag(2)
                                    Text("4×").tag(4)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Divider()

            HStack {
                if w.hasDraft {
                    Label("参数已修改，点击应用生效", systemImage: "circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(colors.accent)
                } else {
                    Text(String(format: "当前：P0 %.1f° · P1 %.1f° · %@",
                                w.applied.p0, w.applied.p1, w.applied.options.baseline.title))
                        .font(.system(size: 13))
                        .foregroundStyle(colors.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button("放弃更改") {
                    w.settings = w.applied
                    w.cancelPreview()
                }
                .disabled(!w.hasDraft || w.busy)

                Button("应用设置") {
                    w.apply(w.settings, action: "深度设置", operation: .applySettings)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!w.hasDraft || w.busy)
            }
        }
        .padding(22)
        .frame(width: 540, height: w.raw ? 540 : 440)
        .onChange(of: w.settings.p0) { _ in w.refreshPreview(enabled: livePreview) }
        .onChange(of: w.settings.p1) { _ in w.refreshPreview(enabled: livePreview) }
        .onDisappear {
            if w.hasDraft {
                w.settings = w.applied
                w.cancelPreview()
            }
        }
    }

    private func phaseRow(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 112, alignment: .leading)
            Slider(value: Binding(
                get: { min(range.upperBound, max(range.lowerBound, value.wrappedValue)) },
                set: { value.wrappedValue = ($0 * 10).rounded() / 10 }
            ), in: range)
            TextField("°", value: value, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                .monospacedDigit()
            Text("°").foregroundStyle(colors.secondary)
        }
    }
}
