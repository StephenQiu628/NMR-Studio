import Foundation

/// Processed real/real plane only; no time-domain or E/A recombination is guessed.
/// Format references (independent implementation):
/// https://github.com/jjhelmus/nmrglue/blob/master/nmrglue/fileio/bruker.py
/// read_pdata, scale_pdata, reorder_submatrix
/// https://openreadout.github.io/openreadout/formats/bruker-nmr.html#processed-data-proclayout
enum Bruker2DReader {
    private static let fm = FileManager.default

    static func canOpen(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &directory) else { return false }
        if !directory.boolValue { return ["2rr", "ser"].contains(url.lastPathComponent) }
        if has2DMarker(url) { return true }
        if url.lastPathComponent == "pdata", !processedChoices(url).isEmpty { return true }
        // A sample root is routed here to get a choice explanation, not silently
        // reduced to the first experiment or a 1D projection.
        return childDirectories(url).contains(where: has2DMarker)
    }

    private static func exists(_ root: URL, _ component: String) -> Bool {
        fm.fileExists(atPath: root.appendingPathComponent(component).path)
    }

    private static func has2DMarker(_ url: URL) -> Bool {
        exists(url, "2rr") || exists(url, "proc2s") || exists(url, "ser") || exists(url, "acqu2s")
            || !processedChoices(url.appendingPathComponent("pdata")).isEmpty
    }

    private static func childDirectories(_ root: URL) -> [URL] {
        let contents = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return contents.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { a, b in
                if let x = Int(a.lastPathComponent), let y = Int(b.lastPathComponent) { return x < y }
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }
    }

    private static func processedChoices(_ pdata: URL) -> [URL] {
        childDirectories(pdata).filter { exists($0, "2rr") && exists($0, "proc2s") }
    }

    private static func resolve(_ url: URL) throws -> URL {
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &directory) else { throw NMRError("找不到二维谱数据。") }
        if !directory.boolValue {
            if url.lastPathComponent == "2rr" { return url.deletingLastPathComponent() }
            if url.lastPathComponent == "ser" { return try resolve(url.deletingLastPathComponent()) }
            throw NMRError("请选择二维实验目录、pdata 目录或 2rr 文件。")
        }
        if exists(url, "2rr") || exists(url, "proc2s") { return url }
        let pdata = url.lastPathComponent == "pdata" ? url : url.appendingPathComponent("pdata")
        let choices = processedChoices(pdata)
        if let one = choices.first(where: { $0.lastPathComponent == "1" }) { return one }
        if choices.count == 1 { return choices[0] }
        if choices.count > 1 {
            throw NMRError("发现多个二维处理版本（\(choices.map(\.lastPathComponent).joined(separator: "、"))），请选择具体 pdata 子目录。")
        }
        if exists(url, "ser") || exists(url, "acqu2s") {
            throw NMRError("本版读取已处理的二维 2rr。此实验只有原始 ser 或缺少二维处理谱，请先在仪器软件处理并保留 procs / proc2s / 2rr。")
        }
        let experiments = childDirectories(url).filter(has2DMarker)
        if !experiments.isEmpty {
            throw NMRError("请选择具体实验目录。此目录中的二维实验：\(experiments.map(\.lastPathComponent).joined(separator: "、"))。")
        }
        throw NMRError("未找到二维 2rr / proc2s。单独的 1r 投影不是二维谱。")
    }

    private static func parameters(_ url: URL) throws -> [String: String] {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 1_048_576 else { throw NMRError("Bruker 参数文件过大。") }
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        var result = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("##$") {
            guard let split = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.index(line.startIndex, offsetBy: 3)..<split])
            let raw = String(line[line.index(after: split)...]).components(separatedBy: "$$")[0]
            result[key] = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    private static func integer(_ p: [String: String], _ key: String, fallback: Int? = nil) throws -> Int {
        if p[key] == nil, let fallback { return fallback }
        guard let value = p[key], let n = Int(value) else { throw NMRError("二维处理参数 \(key) 缺失或无效。") }
        return n
    }

    private static func number(_ p: [String: String], _ key: String) throws -> Double {
        guard let value = p[key], let n = Double(value), n.isFinite else {
            throw NMRError("二维处理参数 \(key) 缺失或不是有限数值。")
        }
        return n
    }

    private static func unquote(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>")))
    }

    static func read(_ url: URL) throws -> NMR2DSpectrum {
        let directory = try resolve(url)
        guard exists(directory, "procs"), exists(directory, "proc2s"), exists(directory, "2rr"),
              !exists(directory, "proc3s"), !exists(directory, "3rrr") else {
            throw NMRError("需要完整的二维 procs / proc2s / 2rr；不接受三维谱或单独投影。")
        }
        let px = try parameters(directory.appendingPathComponent("procs"))
        let py = try parameters(directory.appendingPathComponent("proc2s"))
        for p in [px, py] {
            guard try integer(p, "PPARMOD", fallback: 1) == 1 else { throw NMRError("处理参数维数不是二维。") }
        }
        let width = try integer(px, "SI"), height = try integer(py, "SI")
        guard (2...NMR2DSpectrum.maximumAxisPoints).contains(width),
              (2...NMR2DSpectrum.maximumAxisPoints).contains(height),
              height <= NMR2DSpectrum.maximumPoints / width else {
            throw NMRError("二维矩阵尺寸无效或超过 1677 万点上限。")
        }
        for (p, n) in [(px, width), (py, height)] {
            let stored = try integer(p, "STSI", fallback: 0), start = try integer(p, "STSR", fallback: 0)
            guard (stored == 0 || stored == n) && start == 0 else {
                throw NMRError("暂不读取只保存部分范围的二维处理谱（STSI/STSR）；请导出完整 2rr。")
            }
        }
        func block(_ p: [String: String], _ count: Int) throws -> Int {
            let raw = try integer(p, "XDIM")
            guard raw >= 0 else { throw NMRError("二维 XDIM 不能为负数。") }
            let size = raw == 0 || raw >= count ? count : raw
            guard count % size == 0 else { throw NMRError("二维 SI 必须能被 XDIM 子块尺寸整除。") }
            return size
        }
        let bx = try block(px, width), by = try block(py, height)
        let type = try integer(px, "DTYPP", fallback: 0), order = try integer(px, "BYTORDP")
        guard [0, 2].contains(type), [0, 1].contains(order) else {
            throw NMRError("二维谱仅支持 int32 / float64 和有效的 Bruker 字节序。")
        }
        for (key, value) in [("DTYPP", type), ("BYTORDP", order)] where py[key] != nil {
            guard try integer(py, key) == value else { throw NMRError("二维处理参数的 \(key) 不一致。") }
        }
        // NC_proc belongs to the whole stored plane; do not multiply once per axis.
        let exponent = try integer(px, "NC_proc")
        let scale = pow(2.0, Double(exponent))
        guard scale.isFinite && scale > 0 else { throw NMRError("二维强度缩放 NC_proc 超出有效范围。") }
        let stride = type == 0 ? 4 : 8
        let count = width * height, expectedBytes = count * stride
        let binary = directory.appendingPathComponent("2rr")
        guard try binary.resourceValues(forKeys: [.fileSizeKey]).fileSize == expectedBytes else {
            throw NMRError("2rr 文件大小与 SI / DTYPP 不符：可能被截断、包含额外维度或参数不匹配。")
        }
        let bytes = try Data(contentsOf: binary, options: .mappedIfSafe)
        guard bytes.count == expectedBytes else { throw NMRError("读取时 2rr 文件大小发生变化。") }
        var values = [Double](repeating: 0, count: count)
        try bytes.withUnsafeBytes { raw in
            for row in 0..<height {
                for col in 0..<width {
                    let tile = (row / by) * (width / bx) + col / bx
                    let index = tile * (bx * by) + (row % by) * bx + col % bx
                    let stored: Double
                    if type == 0 {
                        let bits = raw.loadUnaligned(fromByteOffset: index * stride, as: Int32.self)
                        stored = Double(order == 0 ? Int32(littleEndian: bits) : Int32(bigEndian: bits))
                    } else {
                        let bits = raw.loadUnaligned(fromByteOffset: index * stride, as: UInt64.self)
                        stored = Double(bitPattern: order == 0 ? UInt64(littleEndian: bits) : UInt64(bigEndian: bits))
                    }
                    let scaled = stored * scale
                    guard stored.isFinite && scaled.isFinite else { throw NMRError("二维谱含非有限强度，或 NC_proc 导致数值溢出。") }
                    values[row * width + col] = scaled
                }
            }
        }
        let experiment = directory.deletingLastPathComponent().lastPathComponent == "pdata"
            ? directory.deletingLastPathComponent().deletingLastPathComponent() : directory
        let acquisition = (try? parameters(experiment.appendingPathComponent("acqus"))) ?? [:]
        let indirect = (try? parameters(experiment.appendingPathComponent("acqu2s"))) ?? [:]
        func axis(_ p: [String: String], acquisition: [String: String], count: Int, label: String) throws -> NMR2DAxis {
            let frequency = try number(p, "SF"), sweep = try number(p, "SW_p"), offset = try number(p, "OFFSET")
            guard frequency > 0, sweep > 0 else { throw NMRError("二维谱 SF / SW_p 必须为正数。") }
            let nucleus = NMRNucleus.identify(nuc1: acquisition["NUC1"], processedObserved: p["AXNUC"])
            let symbol = nucleus == .proton ? "¹H" : nucleus == .carbon13 ? "¹³C" : unquote(p["AXNUC"])
            let ppm = (0..<count).map { offset - Double($0) * (sweep / frequency / Double(count)) }
            return NMR2DAxis(label: label + (symbol.isEmpty ? "" : " · " + symbol), nucleus: nucleus, ppm: ppm)
        }
        let x = try axis(px, acquisition: acquisition, count: width, label: "F2")
        let y = try axis(py, acquisition: indirect, count: height, label: "F1")
        let pulse = unquote(acquisition["PULPROG"])
        let solvent = unquote(acquisition["SOLVENT"])
        let sample = experiment.deletingLastPathComponent().lastPathComponent
        let result = NMR2DSpectrum(name: sample + " · " + experiment.lastPathComponent,
                                  experiment: .identify(pulseProgram: pulse, nucleus: x.nucleus, dimensions: 2),
                                  pulseProgram: pulse, solvent: solvent.isEmpty ? nil : solvent,
                                  x: x, y: y, values: values, sourcePath: binary.path)
        try result.validate()
        return result
    }
}
