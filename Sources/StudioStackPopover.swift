import SwiftUI

@MainActor
struct StudioStackManagerSheet: View {
    @ObservedObject var w: Workbench
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }

    private func swiftColor(_ hex: UInt32) -> Color {
        Color(.sRGB,
              red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255,
              opacity: 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("叠谱对比（Stacked Plot）").font(.system(size: 22, weight: .semibold))
                    Text("按当前 ppm 窗口对齐显示多张谱图，支持堆叠与重叠模式，并随 PDF/PNG 一并导出。")
                        .font(.system(size: 14)).foregroundStyle(colors.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            HStack(spacing: 12) {
                Picker("显示模式", selection: $w.stackMode) {
                    ForEach(StackDisplayMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 180)

                if w.stackMode == .stacked {
                    HStack(spacing: 8) {
                        Text("堆叠间距").font(.system(size: 14)).foregroundStyle(colors.secondary)
                        Slider(value: $w.stackSpacing, in: 0.10...0.65)
                            .frame(width: 130)
                        Text("\(Int((w.stackSpacing * 100).rounded()))%")
                            .font(.system(size: 14)).monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    }
                }
                Spacer()
                Button {
                    w.openOverlayPanel()
                } label: {
                    Label("添加谱图…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            ScrollView {
                VStack(spacing: 8) {
                    // Primary spectrum row
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(colors.accent)
                            .frame(width: 14, height: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.dataset.name).font(.system(size: 15, weight: .semibold))
                            Text("主谱 · \(w.dataset.format)").font(.system(size: 13)).foregroundStyle(colors.secondary)
                        }
                        Spacer()
                        Text("基准层").font(.system(size: 13)).foregroundStyle(colors.secondary)
                    }
                    .padding(12)
                    .background(colors.raised, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(colors.border, lineWidth: 1))

                    if w.overlays.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "square.3.layers.3d")
                                .font(.system(size: 28))
                                .foregroundStyle(colors.secondary)
                            Text("尚未添加对比谱图").font(.system(size: 16, weight: .medium))
                            Text("点击右上角「添加谱图…」，可导入 Bruker fid/1r、.nmrstudio 工程或双列 CSV。")
                                .font(.system(size: 14))
                                .foregroundStyle(colors.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else {
                        ForEach(w.overlays) { item in
                            HStack(spacing: 10) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(swiftColor(item.colorHex))
                                    .frame(width: 14, height: 14)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 15, weight: .medium))
                                        .lineLimit(1)
                                    Text(item.format)
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                HStack(spacing: 6) {
                                    Text("高度").font(.system(size: 13)).foregroundStyle(colors.secondary)
                                    Slider(value: Binding(
                                        get: { item.scale },
                                        set: { w.setOverlayScale(item.id, scale: $0) }
                                    ), in: 0.2...4.0)
                                    .frame(width: 88)
                                    Text(String(format: "%.1f×", item.scale))
                                        .font(.system(size: 13)).monospacedDigit()
                                        .frame(width: 36, alignment: .trailing)
                                }

                                Button {
                                    w.toggleOverlay(item.id)
                                } label: {
                                    Image(systemName: item.visible ? "eye" : "eye.slash")
                                }
                                .buttonStyle(.borderless)
                                .help(item.visible ? "隐藏此谱" : "显示此谱")

                                Button(role: .destructive) {
                                    w.removeOverlay(item.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .help("移除此对比谱")
                            }
                            .padding(12)
                            .background(colors.raised.opacity(item.visible ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(colors.border, lineWidth: 1))
                        }
                    }
                }
            }

            if !w.overlays.isEmpty {
                HStack {
                    Text("共 \(w.overlays.count + 1) 条谱图参与对比")
                        .font(.system(size: 13)).foregroundStyle(colors.secondary)
                    Spacer()
                    Button("清空全部对比谱", role: .destructive) {
                        w.clearOverlays()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(22)
        .frame(width: 600, height: 460)
    }
}
