import Foundation

/// Factual reference data from the manufacturer's chart, not Mnova executable resources.
/// Existing reference IDs and values remain unchanged for saved calibration records.
enum ExtendedSolventReferences {
    static let source = "Eurisotop, NMR Solvent Data Chart (2018), 295 K, TMS reference; https://www.eurisotop.com/sites/default/files/pdf/ressource_library/eurisotop_solvents_datachart_2018.pdf"
    private static let exchangeNote = "可交换氢：峰位随温度、浓度、含水量和酸碱条件变化；请先核对当前样品的归属。"
    private static let centerNote = "使用整个多重峰的中心；不要把某条裂分分量当作参考位置。表值为 295 K、TMS 参考。"

    private struct Site {
        let key: String
        let nucleus: NMRNucleus
        let name: String
        let ppm: Double
        let exchange: Bool
    }
    private static func h(_ key: String, _ name: String, _ ppm: Double, exchange: Bool = false) -> Site {
        Site(key: key, nucleus: .proton, name: name, ppm: ppm, exchange: exchange)
    }
    private static func c(_ key: String, _ name: String, _ ppm: Double) -> Site {
        Site(key: key, nucleus: .carbon13, name: name, ppm: ppm, exchange: false)
    }
    private static func make(_ id: String, _ name: String, _ aliases: [String], _ sites: [Site]) -> ReferenceSolvent {
        ReferenceSolvent(id: id, name: name, aliases: aliases, lines: sites.map { s in
            ReferenceLine(id: id + "." + s.nucleus.rawValue + "." + s.key,
                          solventID: id, material: name, nucleus: s.nucleus, site: s.name,
                          ppm: s.ppm, note: s.exchange ? exchangeNote : centerNote, source: source)
        })
    }

    static let all: [ReferenceSolvent] = [
        make("acetic-acid-d4", "乙酸 · CD₃COOD", ["acetic acid-d4", "acetic acid", "AcOD-d4", "CD3COOD", "氘代醋酸"], [
            h("methyl", "甲基 · 残余 H", 2.04), h("acid", "羧基 · 可交换 H", 11.65, exchange: true),
            c("methyl", "甲基碳", 20.00), c("carbonyl", "羰基碳", 178.99)
        ]),
        make("cyclohexane-d12", "环己烷 · C₆D₁₂", ["cyclohexane-d12", "cyclohexane", "C6D12"], [
            h("ring", "环上亚甲基 · 残余 H", 1.38), c("ring", "环上亚甲基碳", 26.43)
        ]),
        make("dmf-d7", "N,N-二甲基甲酰胺 · DMF-d₇", ["DMF", "DMF-d7", "N,N-dimethylformamide-d7", "dimethylformamide-d7", "dimethylformamide", "(CD3)2NCDO"], [
            h("formyl", "甲酰基 · 残余 H", 8.03), h("methyl-a", "N-甲基 A · 残余 H", 2.92), h("methyl-b", "N-甲基 B · 残余 H", 2.75),
            c("carbonyl", "甲酰基碳", 163.15), c("methyl-a", "N-甲基碳 A", 34.89), c("methyl-b", "N-甲基碳 B", 29.76)
        ]),
        make("dioxane-d8", "1,4-二氧六环 · Dioxane-d₈", ["1,4-dioxane-d8", "dioxane-d8", "1,4-dioxane", "dioxane", "C4D8O2"], [
            h("ch2", "亚甲基 · 残余 H", 3.53), c("ch2", "亚甲基碳", 66.66)
        ]),
        make("ethanol-d6", "乙醇 · Ethanol-d₆", ["ethanol-d6", "ethanol", "EtOD-d6", "CD3CD2OD", "C2D5OD"], [
            h("methyl", "甲基 · 残余 H", 1.11), h("ch2", "亚甲基 · 残余 H", 3.56), h("oh", "羟基 · 可交换 H", 5.19, exchange: true),
            c("methyl", "甲基碳", 17.31), c("ch2", "亚甲基碳", 56.96)
        ]),
        make("pyridine-d5", "吡啶 · C₅D₅N", ["pyridine-d5", "pyridine", "C5D5N", "Py-d5"], [
            h("h2", "2,6 位 · 残余 H", 8.74), h("h4", "4 位 · 残余 H", 7.58), h("h3", "3,5 位 · 残余 H", 7.22),
            c("c2", "2,6 位碳", 150.35), c("c4", "4 位碳", 135.91), c("c3", "3,5 位碳", 123.87)
        ]),
        make("hfip-d2", "六氟异丙醇 · HFIP-d₂", ["HFIP", "HFIP-d2", "hexafluoroisopropanol-d2", "hexafluoroisopropanol", "1,1,1,3,3,3-hexafluoro-2-propanol-d2", "1,1,1,3,3,3-hexafluoroisopropanol-d2", "(CF3)2CDOD"], [
            h("ch", "次甲基 · 残余 H · 多重峰中心", 4.41), h("oh", "羟基 · 可交换 H", 4.86, exchange: true),
            c("ch", "次甲基碳 · 多重峰中心", 68.07), c("cf3", "CF₃ 碳 · 四重峰中心", 120.66)
        ]),
        make("isopropanol-d8", "异丙醇 · IPA-d₈", ["IPA", "IPA-d8", "isopropanol-d8", "isopropanol", "2-propanol-d8", "2-propanol", "(CD3)2CDOD"], [
            h("methyl", "甲基 · 残余 H", 1.10), h("ch", "次甲基 · 残余 H", 3.89), h("oh", "羟基 · 可交换 H", 5.27, exchange: true),
            c("methyl", "甲基碳", 25.80), c("ch", "次甲基碳", 64.50)
        ]),
        make("dichlorobenzene-d4", "邻二氯苯 · 1,2-C₆D₄Cl₂", ["1,2-dichlorobenzene-d4", "o-dichlorobenzene-d4", "1,2-dichlorobenzene", "o-dichlorobenzene", "ODCB-d4", "C6D4Cl2", "1,2-二氯苯"], [
            h("ring-a", "芳环信号 A · 残余 H", 6.93), h("ring-b", "芳环信号 B · 残余 H", 7.19),
            c("ring-a", "芳环碳 A", 127.19), c("ring-b", "芳环碳 B", 130.04), c("ipso", "连接 Cl 的芳环碳", 132.39)
        ]),
        make("tetrachloroethane-d2", "1,1,2,2-四氯乙烷 · TCE-d₂", ["tetrachloroethane-d2", "1,1,2,2-tetrachloroethane-d2", "tetrachloroethane", "1,1,2,2-tetrachloroethane", "TCE", "TCE-d2", "CDCl2CDCl2", "C2D2Cl4"], [
            h("ch", "次甲基 · 残余 H", 6.00), c("ch", "次甲基碳", 73.78)
        ])
    ]

    // Add missing sites without replacing previously shipped IDs or ppm values.
    private static let supplements: [ReferenceSolvent] = [
        make("cd3od", "氘代甲醇 · CD₃OD", [], [h("oh", "羟基 · 可交换 H", 4.78, exchange: true)]),
        make("toluene-d8", "甲苯-d₈", [], [
            h("ring-a", "芳环信号 A · 残余 H", 7.09), h("ring-b", "芳环信号 B · 残余 H", 7.00), h("ring-c", "芳环信号 C · 残余 H", 6.98),
            c("ipso", "连接甲基的芳环碳", 137.86), c("ring-a", "芳环碳 A", 129.24), c("ring-b", "芳环碳 B", 128.33), c("ring-c", "芳环碳 C", 125.49)
        ])
    ]

    static func extraLines(for id: String) -> [ReferenceLine] { supplements.first { $0.id == id }?.lines ?? [] }

    static let conditionSensitiveIDs: Set<String> = [
        "d2o.proton.hdo", "tfe-d3.proton.oh", "cd3od.proton.oh", "acetic-acid-d4.proton.acid",
        "ethanol-d6.proton.oh", "hfip-d2.proton.oh", "isopropanol-d8.proton.oh"
    ]
    static let protonCenterIDs: Set<String> = [
        "tfe-d3.proton.ch2", "hfip-d2.proton.ch", "dioxane-d8.proton.ch2", "ethanol-d6.proton.methyl",
        "toluene-d8.proton.ring-a", "toluene-d8.proton.ring-c"
    ]
}
