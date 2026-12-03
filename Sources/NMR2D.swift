import Foundation

enum NMRExperimentKind: String, Codable, CaseIterable, Sendable {
    case proton, carbon13, dept, apt, cosy, tocsy, hsqc, hmqc, hmbc, noesy, roesy, unknown1D, unknown2D

    var title: String {
        switch self {
        case .proton: return "¹H"
        case .carbon13: return "¹³C"
        case .dept: return "DEPT"
        case .apt: return "APT"
        case .cosy: return "COSY"
        case .tocsy: return "TOCSY"
        case .hsqc: return "HSQC"
        case .hmqc: return "HMQC"
        case .hmbc: return "HMBC"
        case .noesy: return "NOESY"
        case .roesy: return "ROESY"
        case .unknown1D: return "一维谱"
        case .unknown2D: return "二维谱（未识别实验）"
        }
    }

    static func identify(pulseProgram: String, nucleus: NMRNucleus, dimensions: Int) -> Self {
        let p = pulseProgram.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if dimensions == 2 {
            // Identify the experiment from its pulse program, never from a filename
            // or the mere presence of a second nucleus in an acquisition record.
            if p.contains("hsqc") { return .hsqc }
            if p.contains("hmbc") { return .hmbc }
            if p.contains("hmqc") { return .hmqc }
            if p.contains("noesy") { return .noesy }
            if p.contains("roesy") { return .roesy }
            if p.contains("tocsy") || p.contains("dipsi") || p.contains("mlev") { return .tocsy }
            if p.contains("cosy") { return .cosy }
            return .unknown2D
        }
        if p.contains("dept") { return .dept }
        if p.contains("apt") || p.contains("jmod") { return .apt }
        switch nucleus {
        case .proton: return .proton
        case .carbon13: return .carbon13
        case .unknown: return .unknown1D
        }
    }
}

struct NMR2DAxis: Codable, Equatable, Sendable {
    let label: String
    let nucleus: NMRNucleus
    let ppm: [Double]

    var range: ClosedRange<Double> {
        guard let first = ppm.first, let last = ppm.last, first.isFinite, last.isFinite else { return 0...1 }
        return min(first, last)...max(first, last)
    }
}

struct NMR2DSpectrum: Codable, Sendable {
    // Bounded independently of byte type; callers must validate decoded projects too.
    static let maximumPoints = 16_777_216
    static let maximumAxisPoints = 32_768
    let name: String
    let experiment: NMRExperimentKind
    let pulseProgram: String
    let solvent: String?
    let x: NMR2DAxis             // F2, direct dimension, columns
    let y: NMR2DAxis             // F1, indirect dimension, rows
    let values: [Double]        // row-major: y * width + x; signed, physical scale
    let sourcePath: String

    var width: Int { x.ppm.count }
    var height: Int { y.ppm.count }
    var maxAbs: Double { values.reduce(0) { max($0, abs($1)) } }

    func value(x column: Int, y row: Int) -> Double {
        guard (0..<width).contains(column), (0..<height).contains(row),
              width > 0, row <= (Int.max - column) / width else { return 0 }
        let index = row * width + column
        return values.indices.contains(index) ? values[index] : 0
    }

    func validate() throws {
        guard (2...Self.maximumAxisPoints).contains(width), (2...Self.maximumAxisPoints).contains(height),
              height <= Self.maximumPoints / width, values.count == width * height else {
            throw NMRError("二维谱尺寸无效或超过 1677 万点上限。")
        }
        for axis in [x, y] {
            guard axis.ppm.allSatisfy(\.isFinite),
                  zip(axis.ppm, axis.ppm.dropFirst()).allSatisfy({ $0 > $1 }) else {
                throw NMRError("二维谱的两条 ppm 轴必须有限且严格降序。")
            }
        }
        guard values.allSatisfy(\.isFinite) else { throw NMRError("二维谱包含非有限强度。") }
    }

    /// Synthetic peaks for public examples/UI checks. This is not measured data.
    static func demo(_ kind: NMRExperimentKind = .cosy) -> NMR2DSpectrum {
        let heteronuclear = [.hsqc, .hmqc, .hmbc].contains(kind)
        let n = 192
        let x = NMR2DAxis(label: "F2 · ¹H", nucleus: .proton,
                         ppm: (0..<n).map { 10 - Double($0) * 11 / Double(n) })
        let y = NMR2DAxis(label: heteronuclear ? "F1 · ¹³C" : "F1 · ¹H",
                         nucleus: heteronuclear ? .carbon13 : .proton,
                         ppm: (0..<n).map { (heteronuclear ? 180 : 10) - Double($0) * (heteronuclear ? 190 : 11) / Double(n) })
        let peaks: [(Double, Double, Double)] = heteronuclear
            ? [(7.2, 128, 1), (4.1, 61, 0.8), (1.2, 17, 0.7)]
            : [(7.2, 7.2, 1), (4.1, 4.1, 1), (1.2, 1.2, 1),
               (4.1, 1.2, kind == .noesy ? -0.65 : 0.65), (1.2, 4.1, kind == .noesy ? -0.65 : 0.65)]
        var matrix = [Double](repeating: 0, count: n * n)
        for row in 0..<n {
            for col in 0..<n {
                for (px, py, amp) in peaks {
                    let dx = (x.ppm[col] - px) / 0.085
                    let dy = (y.ppm[row] - py) / (heteronuclear ? 1.4 : 0.085)
                    matrix[row * n + col] += amp * exp(-0.5 * (dx * dx + dy * dy))
                }
            }
        }
        return NMR2DSpectrum(name: "模拟 \(kind.title) · 非实测", experiment: kind,
                             pulseProgram: "synthetic-" + kind.rawValue, solvent: nil,
                             x: x, y: y, values: matrix, sourcePath: "")
    }
}
