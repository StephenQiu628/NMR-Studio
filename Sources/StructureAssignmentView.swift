import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct StructureAssignmentView: View {
    @Binding private var document: StructureAssignmentDocument
    private let availablePeaks: [StructurePeakReference]
    @Environment(\.colorScheme) private var colorScheme
    @State private var image: NSImage?
    @State private var imageSize = CGSize.zero
    @State private var selectedAtomID: UUID?
    @State private var selectedPeakID = ""
    @State private var nameDraft = ""
    @State private var mode = PlacementMode.select
    @State private var pendingImage: StructureImageAsset?
    @State private var confirmReplacement = false
    @State private var confirmDeletion = false
    @State private var error: String?

    private enum PlacementMode: String, CaseIterable, Identifiable {
        case select = "选择标记", add = "添加标记", move = "移动标记"
        var id: String { rawValue }
    }

    init(document: Binding<StructureAssignmentDocument>, availablePeaks: [StructurePeakReference]) {
        _document = document
        self.availablePeaks = availablePeaks
    }

    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }
    private var selectedAtom: StructureAtomLabel? { document.labels.first { $0.id == selectedAtomID } }
    private var selectedIndex: Int? { document.labels.firstIndex { $0.id == selectedAtomID } }
    private var uniquePeaks: [StructurePeakReference] {
        var seen = Set<String>()
        return availablePeaks.filter { seen.insert($0.id).inserted && (try? $0.validate()) != nil }
    }
    private var unlinkedPeaks: [StructurePeakReference] {
        let linked = Set(selectedAtom?.peaks.map(\.id) ?? [])
        return uniquePeaks.filter { !linked.contains($0.id) }
    }

    private func reloadImage() {
        guard let data = document.imageData, let type = document.imageType else {
            image = nil; imageSize = .zero; return
        }
        do {
            let asset = try StructureImageAsset(data: data, type: type)
            image = NSImage(data: asset.data); imageSize = asset.size
        } catch { self.error = error.localizedDescription; image = nil; imageSize = .zero }
    }

    private func requestImage(_ asset: StructureImageAsset) {
        if !document.labels.isEmpty {
            pendingImage = asset
            confirmReplacement = true
        } else { installImage(asset) }
    }

    private func installImage(_ asset: StructureImageAsset) {
        document.replaceImage(with: asset)
        image = NSImage(data: asset.data); imageSize = asset.size
        selectedAtomID = nil; selectedPeakID = ""; nameDraft = ""
        pendingImage = nil; mode = .add
    }

    private func pasteImage() {
        do { requestImage(try StructureImageAsset.readPasteboard()) }
        catch { self.error = error.localizedDescription }
    }

    private func importImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .pdf]
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "选择从 ChemDraw 导出的结构图；PDF 使用第一页。"
        if panel.runModal() == .OK, let url = panel.url {
            do { requestImage(try StructureImageAsset.read(url)) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func select(_ id: UUID?) {
        selectedAtomID = id
        nameDraft = document.labels.first { $0.id == id }?.label ?? ""
        selectedPeakID = ""
    }

    private func click(_ point: CGPoint, rect: CGRect) {
        guard let normalized = StructureImageGeometry.normalizedPoint(point, imageRect: rect) else { return }
        let nearest = document.labels.min { a, b in
            let aa = StructureImageGeometry.displayPoint(x: a.x, y: a.y, imageRect: rect)
            let bb = StructureImageGeometry.displayPoint(x: b.x, y: b.y, imageRect: rect)
            return hypot(aa.x - point.x, aa.y - point.y) < hypot(bb.x - point.x, bb.y - point.y)
        }
        if let atom = nearest {
            let location = StructureImageGeometry.displayPoint(x: atom.x, y: atom.y, imageRect: rect)
            if hypot(location.x - point.x, location.y - point.y) < 20 {
                select(atom.id); return
            }
        }
        switch mode {
        case .select: select(nil)
        case .add:
            guard document.labels.count < 1000 else { error = "结构标记已达 1000 个上限。"; return }
            var number = document.labels.count + 1
            while document.labels.contains(where: { $0.label == "A\(number)" }) { number += 1 }
            let atom = StructureAtomLabel(label: "A\(number)", x: normalized.x, y: normalized.y)
            document.labels.append(atom); select(atom.id)
        case .move:
            guard let index = selectedIndex else { error = "请先选中要移动的结构标记。"; return }
            document.labels[index].x = normalized.x; document.labels[index].y = normalized.y
        }
    }

    private func rename() {
        guard let index = selectedIndex else { return }
        let cleaned = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 80 else { error = "标记名称不能为空，且最多 80 个字符。"; return }
        guard !document.labels.contains(where: { $0.id != selectedAtomID && $0.label == cleaned }) else {
            error = "已有同名结构标记，请使用不同编号或名称。"; return
        }
        document.labels[index].label = cleaned; nameDraft = cleaned
    }

    private func associate() {
        guard let id = selectedAtomID, let peak = unlinkedPeaks.first(where: { $0.id == selectedPeakID }) else { return }
        do { try document.associate(peak, with: id); selectedPeakID = "" }
        catch { self.error = error.localizedDescription }
    }

    private func exportCSV() {
        do { try document.validate() } catch { self.error = error.localizedDescription; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "结构式关联归属.csv"
        if panel.runModal() == .OK, let url = panel.url {
            do { try document.csv().write(to: url, atomically: true, encoding: .utf8) }
            catch { self.error = error.localizedDescription }
        }
    }

    private var imageCanvas: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 24, dy: 24)
            let rect = StructureImageGeometry.fittedRect(image: imageSize, bounds: bounds)
            ZStack(alignment: .topLeading) {
                Color.white
                if let image {
                    Image(nsImage: image).resizable()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    ForEach(document.labels) { atom in
                        let point = StructureImageGeometry.displayPoint(x: atom.x, y: atom.y, imageRect: rect)
                        Text(atom.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(atom.id == selectedAtomID ? Color.white : Color(red: 0.0, green: 0.36, blue: 0.40))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(atom.id == selectedAtomID ? Color(red: 0.0, green: 0.43, blue: 0.47) : Color(red: 0.84, green: 0.97, blue: 0.96), in: Capsule())
                            .overlay(Capsule().stroke(Color(red: 0.0, green: 0.43, blue: 0.47), lineWidth: 1))
                            .position(point)
                            .allowsHitTesting(false)
                    }
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                            guard hypot(value.translation.width, value.translation.height) < 4 else { return }
                            click(value.location, rect: rect)
                        })
                        .accessibilityIdentifier("structure.canvas")
                        .accessibilityLabel("结构图标记画布")
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.on.clipboard").font(.system(size: 34))
                        Text("粘贴或导入结构图").font(.headline)
                        Text("可使用 ChemDraw 复制的图片或 PDF。\n导入后，在原子或基团附近添加编号，再关联谱峰。")
                            .font(.callout).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(Color(red: 0.25, green: 0.35, blue: 0.43))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(colors.border, lineWidth: 1))
    }

    private var markerList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(document.labels) { atom in
                    Button { select(atom.id) } label: {
                        HStack {
                            Text(atom.label).fontWeight(.semibold)
                            Spacer()
                            Text("\(atom.peaks.count) 个关联").font(.caption).foregroundStyle(colors.secondary)
                        }
                        .padding(8).contentShape(Rectangle())
                        .background(atom.id == selectedAtomID ? colors.selection : colors.raised, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("structure.atom." + atom.id.uuidString)
                }
                if document.labels.isEmpty { Text("选择「添加标记」，然后点击结构图。").font(.callout).foregroundStyle(colors.secondary) }
            }
        }
        .frame(minHeight: 70, maxHeight: 140)
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("结构标记").font(.headline)
            markerList
            Divider()
            if let atom = selectedAtom {
                HStack {
                    TextField("原子编号或基团名称", text: $nameDraft)
                        .textFieldStyle(.roundedBorder).onSubmit(rename)
                        .accessibilityIdentifier("structure.atom.name")
                    Button("改名", action: rename).accessibilityIdentifier("structure.rename")
                }
                Text("关联谱峰").font(.headline)
                Picker("选择谱峰", selection: $selectedPeakID) {
                    Text("请选择…").tag("")
                    ForEach(unlinkedPeaks) { peak in Text(peak.displayName).tag(peak.id) }
                }
                .labelsHidden().accessibilityIdentifier("structure.peak.choice")
                Button("关联到「\(atom.label)」", action: associate)
                    .disabled(selectedPeakID.isEmpty)
                    .accessibilityIdentifier("structure.associate")
                if availablePeaks.isEmpty {
                    Text("先在谱图标峰或选取交叉峰，再回到这里关联。").font(.caption).foregroundStyle(colors.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(atom.peaks) { peak in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(peak.displayName).font(.callout).fixedSize(horizontal: false, vertical: true)
                                    if let current = uniquePeaks.first(where: { $0.id == peak.id }), current != peak {
                                        Text("当前谱峰已变化；此项保留关联时的数值，请解除后重新关联确认。")
                                            .font(.caption).foregroundStyle(.orange)
                                    } else if !uniquePeaks.contains(where: { $0.id == peak.id }) {
                                        Text("已保存的关联；当前谱峰列表未包含此项").font(.caption).foregroundStyle(colors.secondary)
                                    }
                                }
                                Spacer(minLength: 4)
                                Button {
                                    if let index = selectedIndex { document.labels[index].peaks.removeAll { $0.id == peak.id } }
                                } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("解除此峰关联")
                            }
                        }
                        if atom.peaks.isEmpty { Text("此标记尚未关联谱峰。").font(.callout).foregroundStyle(colors.secondary) }
                    }
                }.frame(maxHeight: .infinity)
                Button("删除所选标记…", role: .destructive) { confirmDeletion = true }
                    .accessibilityIdentifier("structure.delete")
            } else {
                Text("选中图上的标记或列表行后，可改名并关联一维峰／二维交叉峰。")
                    .font(.callout).foregroundStyle(colors.secondary)
                Spacer()
            }
        }
        .padding(14).frame(width: 310)
        .background(colors.panel, in: RoundedRectangle(cornerRadius: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("结构式关联归属").font(.system(size: 21, weight: .semibold))
                Spacer()
                Button("粘贴结构图", action: pasteImage).accessibilityIdentifier("structure.paste")
                Button("导入图片…", action: importImage).accessibilityIdentifier("structure.import")
                Button("导出归属 CSV…", action: exportCSV).disabled(document.labels.isEmpty)
            }
            Text("在图上标记原子或基团，再选择谱峰建立手工归属。PDF 显示第一页。")
                .font(.callout).foregroundStyle(colors.secondary)
            HStack {
                Picker("标记操作", selection: $mode) {
                    ForEach(PlacementMode.allCases) { item in Text(item.rawValue).tag(item) }
                }.pickerStyle(.segmented).frame(width: 340).disabled(image == nil)
                Text("\(document.labels.count) 个标记 · \(document.labels.reduce(0) { $0 + $1.peaks.count }) 个谱峰关联")
                    .font(.callout).foregroundStyle(colors.secondary)
            }
            HStack(alignment: .top, spacing: 12) {
                imageCanvas.frame(maxWidth: .infinity, maxHeight: .infinity)
                inspector
            }
        }
        .padding(16).frame(minWidth: 800, minHeight: 530)
        .onAppear(perform: reloadImage)
        .onChange(of: document.imageData) { _ in reloadImage() }
        .alert("替换结构图？", isPresented: $confirmReplacement) {
            Button("取消", role: .cancel) { pendingImage = nil }
            Button("替换并清除旧归属", role: .destructive) { if let asset = pendingImage { installImage(asset) } }
        } message: { Text("旧标记的位置属于当前图片。替换后将清除所有结构标记和谱峰关联。") }
        .alert("删除结构标记？", isPresented: $confirmDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                document.labels.removeAll { $0.id == selectedAtomID }
                select(nil)
            }
        } message: { Text("该标记的谱峰关联也会删除。谱图数据不受影响。") }
        .alert("结构归属未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("确定") { error = nil }
        } message: { Text(error ?? "") }
    }
}
