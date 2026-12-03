import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct NMR2DPeak: Identifiable, Codable, Equatable {
    let id: UUID
    var label: String
    let column: Int, row: Int
    let xPPM: Double, yPPM: Double, intensity: Double
}

struct NMR2DProject: Codable {
    let version: Int
    let spectrum: NMR2DSpectrum
    var viewport: NMR2DViewport
    var thresholdFraction: Double
    var showPositive: Bool, showNegative: Bool
    var peaks: [NMR2DPeak]
    var structure: StructureAssignmentDocument

    init(spectrum: NMR2DSpectrum) {
        version=1;self.spectrum=spectrum;viewport=NMR2DViewport(spectrum:spectrum)
        thresholdFraction=0.02;showPositive=true;showNegative=true;peaks=[];structure=StructureAssignmentDocument()
    }
    func validate() throws {
        guard version == 1 else { throw NMRError("不支持此二维工程版本。") }
        try spectrum.validate();try viewport.validate(in:spectrum);try structure.validate()
        guard thresholdFraction.isFinite,(0.0001...0.8).contains(thresholdFraction),peaks.count<=20_000,
              Set(peaks.map(\.id)).count == peaks.count else { throw NMRError("二维谱设置或交叉峰列表无效。") }
        for p in peaks {
            guard (0..<spectrum.width).contains(p.column),(0..<spectrum.height).contains(p.row),
                  !p.label.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,p.label.count<=200,
                  p.xPPM == spectrum.x.ppm[p.column],p.yPPM == spectrum.y.ppm[p.row],
                  p.intensity == spectrum.value(x:p.column,y:p.row) else { throw NMRError("交叉峰坐标与谱矩阵不一致。") }
        }
        let peaksByID=Dictionary(uniqueKeysWithValues:peaks.map { ($0.id.uuidString,$0) })
        for label in structure.labels {
            for linked in label.peaks {
                guard let p=peaksByID[linked.id],
                      linked.xPPM==p.xPPM,linked.yPPM==p.yPPM else { throw NMRError("结构归属引用了不存在或已变更的交叉峰。") }
            }
        }
    }
    static func read(_ url: URL) throws -> NMR2DProject {
        let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size>0,size<=256*1024*1024 else { throw NMRError("二维工程为空或超过 256 MB。") }
        let data=try Data(contentsOf:url,options:.mappedIfSafe)
        let project=try PropertyListDecoder().decode(Self.self,from:data)
        try project.validate();return project
    }
    func write(_ url: URL) throws {
        try validate()
        let encoder=PropertyListEncoder();encoder.outputFormat = .binary
        let data=try encoder.encode(self)
        guard data.count<=256*1024*1024 else { throw NMRError("二维工程超过 256 MB，未写入。") }
        try data.write(to:url,options:.atomic)
    }
}

/// Native 2D windows live outside the one-dimensional SwiftUI WindowGroup.
/// Keep command enablement in sync with both document edits and native focus.
@MainActor
final class NMR2DCommandState: ObservableObject {
    static let shared=NMR2DCommandState()
    @Published private(set) var revision=0
    private var focusObservers=Set<AnyCancellable>()
    private init() {
        for name in [NSWindow.didBecomeKeyNotification,NSWindow.didResignKeyNotification,NSWindow.willCloseNotification] {
            NotificationCenter.default.publisher(for:name).receive(on:RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }.store(in:&focusObservers)
        }
    }
    func observe(_ store: NMR2DStore) -> AnyCancellable {
        store.objectWillChange.sink { [weak self] _ in self?.refresh() }
    }
    func refresh() { revision &+= 1 }
}

@MainActor
final class NMR2DStore: ObservableObject {
    let spectrum: NMR2DSpectrum
    @Published private(set) var viewport: NMR2DViewport
    @Published private(set) var peaks: [NMR2DPeak]
    @Published private(set) var thresholdFraction: Double
    @Published var showPositive: Bool { didSet { if oldValue != showPositive { changed() } } }
    @Published var showNegative: Bool { didSet { if oldValue != showNegative { changed() } } }
    @Published private(set) var structure: StructureAssignmentDocument
    @Published var selectedPeakID: UUID?
    @Published var showStructure=false
    @Published var tool: NMR2DTool = .pick
    @Published var status = "点击峰附近可捕捉交叉峰；框选模式可缩放。"
    @Published var error: String?
    @Published private(set) var dirty = false
    @Published private(set) var isRendering = true
    @Published private(set) var contours: [NMR2DContourSegment] = []
    @Published private(set) var grid: NMR2DRenderGrid?
    @Published private(set) var undoStack: [NMR2DProject] = []
    @Published private(set) var redoStack: [NMR2DProject] = []
    var projectURL: URL?
    private var renderToken=UUID()
    private var renderTask: Task<Void,Never>?
    private var renderWorker: Task<(NMR2DRenderGrid,[NMR2DContourSegment]),Never>?
    private var restoring=false
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    fileprivate init(validatedProject project: NMR2DProject, url: URL? = nil, prepareRendering: Bool = true) {
        spectrum=project.spectrum;viewport=project.viewport;peaks=project.peaks
        thresholdFraction=project.thresholdFraction;showPositive=project.showPositive;showNegative=project.showNegative
        structure=project.structure;projectURL=url
        if prepareRendering { rebuild() } else { isRendering=false }
    }
    convenience init(project: NMR2DProject, url: URL? = nil, prepareRendering: Bool = true) throws {
        try project.validate()
        self.init(validatedProject:project,url:url,prepareRendering:prepareRendering)
    }
    convenience init(spectrum: NMR2DSpectrum, prepareRendering: Bool = true) throws {
        try self.init(project:NMR2DProject(spectrum:spectrum),prepareRendering:prepareRendering)
    }
    var project: NMR2DProject {
        var p=NMR2DProject(spectrum:spectrum)
        p.viewport=viewport;p.peaks=peaks;p.structure=structure;p.thresholdFraction=thresholdFraction
        p.showPositive=showPositive;p.showNegative=showNegative;return p
    }
    private func changed() { if !restoring { dirty=true } }
    private func record() {
        undoStack.append(project)
        if undoStack.count>30 { undoStack.removeFirst() }
        redoStack.removeAll();dirty=true
    }
    private func restore(_ p: NMR2DProject) {
        restoring=true
        viewport=p.viewport;peaks=p.peaks;structure=p.structure;thresholdFraction=p.thresholdFraction
        showPositive=p.showPositive;showNegative=p.showNegative
        selectedPeakID=nil;restoring=false;dirty=true;rebuild()
    }
    func undo() {
        guard let previous=undoStack.popLast() else { return }
        redoStack.append(project);restore(previous)
    }
    func redo() {
        guard let next=redoStack.popLast() else { return }
        undoStack.append(project);restore(next)
    }
    func setStructure(_ value: StructureAssignmentDocument) {
        guard value != structure else { return }
        do {
            var p=project;p.structure=value;try p.validate()
            record();structure=value
        } catch { self.error=error.localizedDescription }
    }
    var structureBinding: Binding<StructureAssignmentDocument> {
        Binding(get:{self.structure},set:{self.setStructure($0)})
    }
    var availablePeaks: [StructurePeakReference] {
        peaks.map { StructurePeakReference(id:$0.id.uuidString,label:$0.label,xPPM:$0.xPPM,yPPM:$0.yPPM,experiment:spectrum.experiment.title) }
    }
    func setThreshold(_ value: Double) {
        let v=min(0.8,max(0.0001,value));guard v.isFinite,v != thresholdFraction else { return }
        thresholdFraction=v;dirty=true;rebuild()
    }
    func setViewport(_ value: NMR2DViewport) {
        guard value != viewport else { return }
        do { try value.validate(in:spectrum);record();viewport=value;rebuild() }
        catch { self.error=error.localizedDescription }
    }
    func resetViewport() { setViewport(NMR2DViewport(spectrum:spectrum)) }
    func rename(_ id: UUID, to text: String) {
        let name=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,name.count<=200,let i=peaks.firstIndex(where:{$0.id==id}),peaks[i].label != name else { return }
        record();peaks[i].label=name
        for j in structure.labels.indices {
            for k in structure.labels[j].peaks.indices where structure.labels[j].peaks[k].id==id.uuidString {
                structure.labels[j].peaks[k].label=name
            }
        }
    }
    func delete(_ id: UUID) {
        guard peaks.contains(where:{$0.id==id}) else { return }
        record();peaks.removeAll{$0.id==id}
        for i in structure.labels.indices { structure.labels[i].peaks.removeAll{$0.id==id.uuidString} }
        if selectedPeakID==id { selectedPeakID=nil }
    }
    /// Exact full-resolution peak selection within a bounded ppm rectangle.
    func pick(x: Double, y: Double, toleranceX: Double, toleranceY: Double) {
        guard x.isFinite,y.isFinite,toleranceX.isFinite,toleranceY.isFinite,toleranceX>0,toleranceY>0 else { return }
        let radiusX=max(toleranceX,abs(spectrum.x.ppm[0]-spectrum.x.ppm[1])*0.6)
        let radiusY=max(toleranceY,abs(spectrum.y.ppm[0]-spectrum.y.ppm[1])*0.6)
        let cols=spectrum.x.ppm.indices.filter { abs(spectrum.x.ppm[$0]-x)<=radiusX }
        let rows=spectrum.y.ppm.indices.filter { abs(spectrum.y.ppm[$0]-y)<=radiusY }
        guard !cols.isEmpty,!rows.isEmpty,cols.count*rows.count<=1_000_000 else {
            status="请在更接近交叉峰的位置点击，或先放大谱区。";return
        }
        var best:(col:Int,row:Int,value:Double,distance:Double)?
        for row in rows {
            for col in cols {
                let v=spectrum.value(x:col,y:row)
                guard v != 0,(v>0 && showPositive)||(v<0 && showNegative) else { continue }
                let d=pow((spectrum.x.ppm[col]-x)/toleranceX,2)+pow((spectrum.y.ppm[row]-y)/toleranceY,2)
                var local=true
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let cx=col+dx,cy=row+dy
                        if (0..<spectrum.width).contains(cx),(0..<spectrum.height).contains(cy) {
                            let neighbor=spectrum.value(x:cx,y:cy)
                            if v>0 ? neighbor>v : neighbor<v { local=false }
                        }
                    }
                }
                guard local else { continue }
                if best == nil || abs(v)>abs(best!.value) || (abs(v)==abs(best!.value) && d<best!.distance) { best=(col,row,v,d) }
            }
        }
        guard let best else { status="附近没有符合所选正/负信号的局部峰顶，请放大后重选。";return }
        if let existing=peaks.first(where:{$0.column==best.col && $0.row==best.row}) {
            selectedPeakID=existing.id;status="已选中 \(existing.label)。";return
        }
        guard peaks.count<20_000 else { error="交叉峰数量已达到上限。";return }
        record()
        var number=peaks.count+1
        while peaks.contains(where:{$0.label=="P\(number)"}) { number+=1 }
        let p=NMR2DPeak(id:UUID(),label:"P\(number)",column:best.col,row:best.row,
                       xPPM:spectrum.x.ppm[best.col],yPPM:spectrum.y.ppm[best.row],intensity:best.value)
        peaks.append(p);selectedPeakID=p.id
        status=String(format:"已记录 %@：F2 %.4f / F1 %.4f ppm（%@）。",p.label,p.xPPM,p.yPPM,p.intensity>0 ? "正峰":"负峰")
    }
    func csv() -> String {
        func quote(_ s:String)->String { "\""+s.replacingOccurrences(of:"\"",with:"\"\"")+"\"" }
        var rows=["label,experiment,F2_ppm,F1_ppm,intensity,structure_labels"]
        for p in peaks {
            let labels=structure.labels.filter{$0.peaks.contains{$0.id==p.id.uuidString}}.map(\.label).joined(separator:"; ")
            rows.append([quote(p.label),quote(spectrum.experiment.title),String(p.xPPM),String(p.yPPM),String(p.intensity),quote(labels)].joined(separator:","))
        }
        return rows.joined(separator:"\n")+"\n"
    }
    func save(to url: URL) throws { try project.write(url);projectURL=url;dirty=false }

    private func rebuild() {
        renderTask?.cancel();renderWorker?.cancel()
        let token=UUID();renderToken=token;isRendering=true
        let spectrum=spectrum,existing=grid,fraction=thresholdFraction,viewport=viewport
        renderTask=Task { [weak self] in
            try? await Task.sleep(nanoseconds:120_000_000)
            guard !Task.isCancelled else { return }
            let worker=Task.detached(priority:.userInitiated) {
                let prepared=existing?.viewport == viewport ? existing! : NMR2DRenderGrid(spectrum:spectrum,viewport:viewport,globalMaximum:existing?.maximum)
                return (prepared,prepared.contours(fraction:fraction))
            }
            self?.renderWorker=worker
            let result=await worker.value
            guard !Task.isCancelled,let self,self.renderToken==token else { return }
            self.grid=result.0;self.contours=result.1;self.isRendering=false
            if result.1.count>=300_000 {
                self.status="密集轮廓已简化显示；可提高轮廓起点。选峰仍使用完整矩阵。"
            }
        }
    }
}

@MainActor
struct NMR2DWorkspace: View {
    @ObservedObject var store: NMR2DStore
    let save: (Bool)->Bool
    let export: (String)->Void
    @Environment(\.colorScheme) private var scheme
    @State private var renameText=""
    private var colors: StudioColors { StudioColors(dark:scheme == .dark) }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:14) {
                Label(store.spectrum.experiment.title,systemImage:"square.grid.3x3").font(.title2.bold())
                Text(store.spectrum.name).lineLimit(1).foregroundStyle(colors.secondary)
                Spacer()
                Button("打开二维谱…") { NMR2DWindowController.openPanel() }
                Button("保存") { _=save(false) }.accessibilityIdentifier("nmr2d.save")
                Menu("导出") { Button("交叉峰 CSV…") { export("csv") };Button("谱图 PDF…") { export("pdf") };Button("谱图 PNG…") { export("png") } }.fixedSize()
                Button("结构式与归属") { store.showStructure=true }.accessibilityIdentifier("nmr2d.structure")
                StudioAppearanceMenu()
            }.controlSize(.large).padding(16).background(colors.panel)
            Divider()
            HStack(spacing:0) {
                VStack(spacing:6) {
                    HStack {
                        Picker("操作",selection:$store.tool) { ForEach(NMR2DTool.allCases,id:\.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).frame(width:270)
                        Button("全谱") { store.resetViewport() }.accessibilityIdentifier("nmr2d.reset")
                        Button { store.undo() } label:{ Image(systemName:"arrow.uturn.backward") }.disabled(!store.canUndo)
                        Button { store.redo() } label:{ Image(systemName:"arrow.uturn.forward") }.disabled(!store.canRedo)
                        Spacer()
                        if store.isRendering { ProgressView().controlSize(.small);Text("绘制等高线…").font(.caption) }
                    }.padding(.horizontal,14).padding(.top,12)
                    NMR2DPlot(store:store,dark:scheme == .dark).accessibilityIdentifier("nmr2d.plot")
                }
                Divider()
                sidebar.frame(width:320).background(colors.panel)
            }
            Divider()
            HStack {
                Text(store.status).lineLimit(2)
                Spacer()
                Text("\(store.spectrum.width) × \(store.spectrum.height) · 已处理二维谱"+(store.dirty ? " · 未保存":""))
            }.font(.caption).foregroundStyle(colors.secondary).padding(9).background(colors.panel)
        }
        .frame(minWidth:1100,minHeight:720)
        .sheet(isPresented:$store.showStructure) {
            VStack(alignment:.leading,spacing:10) {
                HStack { Text("结构式与交叉峰归属").font(.title2.bold());Spacer();Button("完成") { store.showStructure=false } }
                StructureAssignmentView(document:store.structureBinding,availablePeaks:store.availablePeaks)
            }.padding(16).frame(minWidth:950,minHeight:650).studioTheme()
        }
        .alert("二维谱操作未完成",isPresented:Binding(get:{store.error != nil},set:{if !$0 {store.error=nil}})) {
            Button("确定") { store.error=nil }
        } message:{ Text(store.error ?? "") }
        .onChange(of:store.selectedPeakID) { id in renameText=store.peaks.first{$0.id==id}?.label ?? "" }
    }
    private var sidebar: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("显示与交叉峰").font(.title3.bold())
            Text("\(store.spectrum.pulseProgram) · \(store.spectrum.solvent ?? "未注明溶剂")").font(.caption).foregroundStyle(colors.secondary)
            HStack {
                Toggle("正峰",isOn:$store.showPositive).toggleStyle(.checkbox).tint(.teal)
                Toggle("负峰",isOn:$store.showNegative).toggleStyle(.checkbox).tint(.pink)
            }
            Text(String(format:"轮廓起点：最大强度的 %.2f%%",store.thresholdFraction*100)).font(.callout)
            Slider(value:Binding(get:{log10(store.thresholdFraction)},set:{store.setThreshold(pow(10,$0))}),in: -4 ... log10(0.8))
                .accessibilityIdentifier("nmr2d.threshold")
            Text("青色为正峰，玫红为负峰。投影显示绝对强度最大值；原始矩阵不变。").font(.caption).foregroundStyle(colors.secondary)
            Divider()
            HStack { Text("交叉峰").font(.headline);Spacer();Text("\(store.peaks.count)").foregroundStyle(colors.secondary) }
            if store.peaks.isEmpty { Text("切换到“选交叉峰”，点击谱图上的信号。选峰使用原始分辨率。").foregroundStyle(colors.secondary).padding(.vertical,10) }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:4) {
                    ForEach(store.peaks) { p in
                        Button { store.selectedPeakID=p.id } label:{
                            HStack(alignment:.top) {
                                Text(p.label).fontWeight(.semibold).frame(width:45,alignment:.leading)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(String(format:"F2 %.4f · F1 %.4f",p.xPPM,p.yPPM)).monospacedDigit()
                                    Text((p.intensity>0 ? "正峰":"负峰")+" · "+String(format:"%.3g",p.intensity)).font(.caption).foregroundStyle(colors.secondary)
                                }
                                Spacer(minLength:0)
                            }.padding(8).frame(maxWidth:.infinity,alignment:.leading)
                                .background(store.selectedPeakID==p.id ? colors.selection:Color.clear,in:RoundedRectangle(cornerRadius:6))
                        }.buttonStyle(.plain).accessibilityIdentifier("nmr2d.peak."+p.id.uuidString)
                    }
                }
            }
            if let id=store.selectedPeakID {
                Divider()
                TextField("交叉峰名称",text:$renameText).textFieldStyle(.roundedBorder)
                HStack {
                    Button("改名") { store.rename(id,to:renameText) }
                    Button("删除峰") { store.delete(id) }.foregroundStyle(.red)
                    Spacer()
                }
                Text("删除会同时移除该峰的结构关联，可撤销。").font(.caption).foregroundStyle(colors.secondary)
            }
        }.padding(16)
    }
}

@MainActor
final class NMR2DWindowController: NSObject, NSWindowDelegate {
    private static var controllers=[UUID:NMR2DWindowController]()
    private static var loading=Set<URL>()
    let identifier=UUID()
    let store: NMR2DStore
    let window: NSWindow
    private var commandObservation: AnyCancellable?
    private static var activeController: NMR2DWindowController? {
        // SwiftUI structure sheets have their own key window. Route commands to
        // their owning document instead of a still-open 1D scene behind them.
        guard var owner=NSApp.keyWindow else { return nil }
        while let parent=owner.sheetParent ?? owner.parent { owner=parent }
        return controllers.values.first{$0.window===owner}
    }
    static var activeStore: NMR2DStore? { activeController?.store }
    static func saveActive(asNew: Bool = false) -> Bool { activeController?.save(asNew:asNew) ?? false }
    static func mayTerminate() -> Bool { controllers.values.allSatisfy{$0.mayClose()} }

    static func openPanel() {
        let panel=NSOpenPanel();panel.canChooseFiles=true;panel.canChooseDirectories=true
        panel.message="选择二维 Bruker 实验目录、2rr，或 .nmrstudio2d 工程。";panel.prompt="打开二维谱"
        if panel.runModal() == .OK,let url=panel.url { do { try open(url) } catch { present(error) } }
    }
    static func open(_ url: URL) throws {
        guard url.isFileURL,FileManager.default.fileExists(atPath:url.path) else { throw NMRError("二维谱路径不存在。") }
        let url=url.standardizedFileURL
        guard !loading.contains(url) else { return }
        loading.insert(url)
        Task {
            do {
                let project=try await Task.detached(priority:.userInitiated) {
                    if url.pathExtension.lowercased()=="nmrstudio2d" { return try NMR2DProject.read(url) }
                    let project=NMR2DProject(spectrum:try Bruker2DReader.read(url))
                    try project.validate();return project
                }.value
                let controller=try NMR2DWindowController(project:project,url:url.pathExtension.lowercased()=="nmrstudio2d" ? url:nil,alreadyValidated:true)
                controllers[controller.identifier]=controller;controller.window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps:true)
            } catch { present(error) }
            loading.remove(url)
        }
    }
    @discardableResult static func show(spectrum: NMR2DSpectrum) throws -> NMR2DWindowController {
        let controller=try NMR2DWindowController(project:NMR2DProject(spectrum:spectrum),url:nil)
        controllers[controller.identifier]=controller;controller.window.makeKeyAndOrderFront(nil)
        return controller
    }
    private static func present(_ error: Error) {
        let alert=NSAlert();alert.messageText="无法打开二维谱";alert.informativeText=error.localizedDescription;alert.runModal()
    }
    private init(project: NMR2DProject,url: URL?,alreadyValidated: Bool = false) throws {
        if !alreadyValidated { try project.validate() }
        store=NMR2DStore(validatedProject:project,url:url)
        window=NSWindow(contentRect:CGRect(x:120,y:100,width:1320,height:850),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        super.init()
        window.title="NMR Studio · \(project.spectrum.name) · \(project.spectrum.experiment.title)"
        window.isReleasedWhenClosed=false;window.delegate=self;window.tabbingMode = .disallowed
        let content=NMR2DWorkspace(store:store,save:{[weak self] in self?.save(asNew:$0) ?? false},export:{[weak self] in self?.export($0)}).studioTheme()
        window.contentView=NSHostingView(rootView:content)
        window.minSize=NSSize(width:1100,height:720)
        commandObservation=NMR2DCommandState.shared.observe(store)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { mayClose() }
    func windowWillClose(_ notification: Notification) {
        Self.controllers.removeValue(forKey:identifier);NMR2DCommandState.shared.refresh()
    }
    private func mayClose() -> Bool {
        guard store.dirty else { return true }
        let alert=NSAlert();alert.messageText="保存二维谱工程的更改？"
        alert.informativeText="工程会保存谱矩阵、交叉峰、结构图和归属。"
        alert.addButton(withTitle:"保存");alert.addButton(withTitle:"取消");alert.addButton(withTitle:"放弃更改")
        let result=alert.runModal()
        if result == .alertFirstButtonReturn { return save(asNew:false) }
        return result == .alertThirdButtonReturn
    }
    @discardableResult func save(asNew: Bool) -> Bool {
        var url=asNew ? nil:store.projectURL
        if url==nil {
            let panel=NSSavePanel();panel.allowedContentTypes=[UTType(filenameExtension:"nmrstudio2d") ?? .data]
            panel.nameFieldStringValue=store.spectrum.name+".nmrstudio2d"
            guard panel.runModal() == .OK,let chosen=panel.url else { return false };url=chosen
        }
        do { try store.save(to:url!);store.status="二维工程已保存。";return true }
        catch { store.error=error.localizedDescription;return false }
    }
    private func export(_ type: String) {
        let panel=NSSavePanel();panel.allowedContentTypes=[type=="pdf" ? .pdf:type=="png" ? .png:.commaSeparatedText]
        panel.nameFieldStringValue=store.spectrum.name+"-"+(type=="csv" ? "交叉峰":"二维谱")+"."+type
        guard panel.runModal() == .OK,let url=panel.url else { return }
        do {
            if type=="csv" { try store.csv().write(to:url,atomically:true,encoding:.utf8) }
            else {
                guard !store.isRendering else { throw NMRError("等高线仍在绘制，请完成后导出。") }
                let plot=NMR2DPlotView(frame:CGRect(x:0,y:0,width:1400,height:1000));plot.store=store;plot.dark=false
                try plot.export(to:url,pdf:type=="pdf")
            }
            store.status="已导出 "+url.lastPathComponent
        } catch { store.error=error.localizedDescription }
    }
}
