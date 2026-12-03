import Foundation

@MainActor
enum BrukerExperimentBrowserCheck {
    static func run() throws {
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw NMRError("Bruker experiment browser: " + message) }
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("nmr-browser-test-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        @discardableResult
        func experiment(_ name: String, _ metadata: String, indirect: String? = nil) throws -> URL {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try metadata.write(to: url.appendingPathComponent("acqus"), atomically: true, encoding: .utf8)
            if let indirect { try indirect.write(to: url.appendingPathComponent("acqu2s"), atomically: true, encoding: .utf8) }
            return url
        }
        let carbon = try experiment("10", "##$PARMODE= 0\n##$NUC1= <13C>\n##$PULPROG= <zgpg>\n")
        let proton = try experiment("2", "##$PARMODE= 0\n##$NUC1= <1H>\n##$NUC2= <13C>\n##$PULPROG= <zg30>\n")
        let hsqc = try experiment("3", "##$PARMODE= 1 $$ two-dimensional\n##$NUC1= <1H>\n##$PULPROG= <hsqcetgp>\n",
                                  indirect: "##$NUC1= <13C>\n")
        try experiment("11", "##$PARMODE= 0\n##$NUC1= <13C>\n##$PULPROG= <dept135>\n")
        try experiment("12", "##$NUC1= <1H>\n##$PULPROG= <cosygpppqf>\n", indirect: "##$NUC1= <1H>\n")
        try experiment("13", "##$PARMODE= 0\n##$NUC1= <13C>\n##$PULPROG= <jmod>\n")
        try experiment("99", "##$PARMODE= 2\n##$NUC1= <1H>\n##$PULPROG= <hsqc>\n")
        try experiment(".hidden", "##$PARMODE= 0\n")
        try experiment("pdata/1000", "##$PARMODE= 0\n##$NUC1= <1H>\n")
        try experiment("unrelated/nested", "##$PARMODE= 0\n##$NUC1= <1H>\n")
        try fm.createDirectory(at: hsqc.appendingPathComponent("pdata/1000"), withIntermediateDirectories: true)
        try Data([0]).write(to: hsqc.appendingPathComponent("pdata/1000/1r"))
        // Explicit acquisition dimension wins over a decoupler or stale extra file.
        try "##$NUC1= <13C>\n".write(to: proton.appendingPathComponent("acqu2s"), atomically: true, encoding: .utf8)

        let summaries = try BrukerExperimentBrowser.experiments(in: root)
        try require(summaries.map(\.number) == ["2", "3", "10", "11", "12", "13"],
                    "only direct 1D/2D experiments, numeric order, no hidden directories/projections/nested experiments/3D")
        try require(summaries.map(\.kind) == [.proton, .hsqc, .carbon13, .dept, .cosy, .apt], "pulse program and observed nucleus classify each experiment")
        try require(summaries[0].dimensions == 1 && summaries[0].nucleus == .proton && summaries[0].indirectNucleus == nil,
                    "NUC2 and a stale acqu2s do not turn explicit 1D into 2D")
        try require(summaries[1].dimensions == 2 && summaries[1].indirectNucleus == .carbon13 &&
                    summaries[1].title.contains("¹H / ¹³C") && summaries[1].pulseProgram == "hsqcetgp", "HSQC title includes both axes")
        for url in [proton, carbon, hsqc, hsqc.appendingPathComponent("acqus"), hsqc.appendingPathComponent("pdata"),
                    hsqc.appendingPathComponent("pdata/1000"), root.appendingPathComponent("pdata"), root.appendingPathComponent("absent")] {
            try require(try BrukerExperimentBrowser.experiments(in: url).isEmpty, "non-container stays on its import route: " + url.lastPathComponent)
        }
        try require(BrukerExperimentBrowser.choose([]) == nil && BrukerExperimentBrowser.choose([summaries[1]]) == summaries[1].url,
                    "zero candidates cancels; one candidate opens directly")

        let malformed = try experiment("broken", "##$PARMODE= invalid\n")
        var refused = false
        do { _ = try BrukerExperimentBrowser.experiments(in: root) } catch { refused = true }
        try require(refused, "malformed PARMODE is reported")
        try Data(repeating: 65, count: 1_048_577).write(to: malformed.appendingPathComponent("acqus"))
        refused = false
        do { _ = try BrukerExperimentBrowser.experiments(in: root) } catch { refused = true }
        try require(refused, "oversized acquisition metadata is bounded")

        if let path = ProcessInfo.processInfo.environment["NMRSTUDIO_BROWSER_FIXTURE"], !path.isEmpty {
            let actual = try BrukerExperimentBrowser.experiments(in: URL(fileURLWithPath: path))
            try require(actual.map(\.number) == ["1", "2", "3"] && actual.map(\.kind) == [.proton, .carbon13, .hsqc],
                        "provided sample contains 1H, 13C and HSQC")
            print("PASS read-only sample browser: " + actual.map(\.title).joined(separator: "; "))
        }
        print("PASS experiment browser: numeric discovery, classification, projection exclusion and metadata bounds")
    }
}
