import AppKit

struct BrukerExperimentSummary: Equatable, Sendable {
    let url: URL
    let number: String
    let kind: NMRExperimentKind
    let pulseProgram: String
    let nucleus: NMRNucleus
    let dimensions: Int
    let indirectNucleus: NMRNucleus?

    var title: String {
        func symbol(_ nucleus: NMRNucleus) -> String {
            switch nucleus { case .proton: return "¹H"; case .carbon13: return "¹³C"; case .unknown: return "未知核种" }
        }
        func oneLine(_ value: String) -> String {
            String(value.components(separatedBy: .newlines).joined(separator: " ").prefix(160))
        }
        let axes = dimensions == 2 ? symbol(nucleus) + " / " + symbol(indirectNucleus ?? .unknown) : symbol(nucleus)
        let pulse = pulseProgram.isEmpty ? "未注明脉冲程序" : oneLine(pulseProgram)
        return "\(oneLine(number)) · \(kind.title) · \(axes) · \(pulse)"
    }
}

enum BrukerExperimentBrowser {
    private static let fm = FileManager.default

    /// Only a sample container is expanded. A selected experiment or processed
    /// spectrum keeps its original import route, including 1D projections.
    static func experiments(in url: URL) throws -> [BrukerExperimentSummary] {
        guard url.isFileURL else { return [] }
        let root = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue,
              root.lastPathComponent != "pdata",
              root.deletingLastPathComponent().lastPathComponent != "pdata",
              !fm.fileExists(atPath: root.appendingPathComponent("acqus").path) else { return [] }

        let children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var result = [BrukerExperimentSummary]()
        for child in children {
            guard child.lastPathComponent != "pdata",
                  try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
            let acqus = child.appendingPathComponent("acqus")
            guard fm.fileExists(atPath: acqus.path),
                  try acqus.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let p = try parameters(acqus)
            let dimensions: Int
            if let value = p["PARMODE"] {
                guard let mode = Int(value), mode >= 0 else { throw NMRError("实验 \(child.lastPathComponent) 的 PARMODE 无效。") }
                guard mode <= 1 else { continue } // This browser currently offers 1D and 2D experiments.
                dimensions = mode + 1
            } else {
                dimensions = fm.fileExists(atPath: child.appendingPathComponent("acqu2s").path)
                    || fm.fileExists(atPath: child.appendingPathComponent("ser").path) ? 2 : 1
            }
            let indirect: NMRNucleus?
            let acqu2s = child.appendingPathComponent("acqu2s")
            if dimensions == 2, fm.fileExists(atPath: acqu2s.path) {
                indirect = NMRNucleus.identify(nuc1: try parameters(acqu2s)["NUC1"])
            } else { indirect = dimensions == 2 ? .unknown : nil }
            let pulse = unquote(p["PULPROG"])
            let nucleus = NMRNucleus.identify(nuc1: p["NUC1"])
            result.append(BrukerExperimentSummary(url: child, number: child.lastPathComponent,
                          kind: .identify(pulseProgram: pulse, nucleus: nucleus, dimensions: dimensions),
                          pulseProgram: pulse, nucleus: nucleus, dimensions: dimensions, indirectNucleus: indirect))
        }
        return result.sorted {
            let order = $0.number.compare($1.number, options: [.numeric, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            return order == .orderedSame ? $0.number < $1.number : order == .orderedAscending
        }
    }

    @MainActor
    static func choose(_ candidates: [BrukerExperimentSummary]) -> URL? {
        guard let first = candidates.first else { return nil }
        guard candidates.count > 1 else { return first.url }
        let alert = NSAlert()
        alert.messageText = "选择 Bruker 实验"
        alert.informativeText = "此样品包含多组实验，请选择需要打开的谱图。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "打开")
        alert.addButton(withTitle: "取消")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 560, height: 28), pullsDown: false)
        picker.addItems(withTitles: candidates.map(\.title))
        picker.selectItem(at: 0)
        picker.setAccessibilityLabel("Bruker 实验")
        picker.setAccessibilityIdentifier("bruker.experiment.choice")
        alert.accessoryView = picker
        alert.window.initialFirstResponder = picker
        guard alert.runModal() == .alertFirstButtonReturn,
              candidates.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return candidates[picker.indexOfSelectedItem].url
    }

    private static func parameters(_ url: URL) throws -> [String: String] {
        let limit = 1_048_576
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map({ $0 <= limit }) == true else {
            throw NMRError("Bruker 实验参数文件超过 1 MB 或无法读取大小。")
        }
        let data = try Data(contentsOf: url)
        guard data.count <= limit else { throw NMRError("读取时 Bruker 实验参数文件大小发生变化。") }
        var result = [String: String]()
        for source in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let line = source.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("##$"), let cut = line.firstIndex(of: "=") else { continue }
            let key = line[line.index(line.startIndex, offsetBy: 3)..<cut].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: cut)...].components(separatedBy: "$$")[0]
            result[key] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    private static func unquote(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>")))
    }
}
