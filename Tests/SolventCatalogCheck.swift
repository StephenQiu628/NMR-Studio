import AppKit

@MainActor
enum SolventCatalogCheck {
    private static func target(_ id: String) throws -> NRTarget {
        guard let value = StudioReferences.targets.first(where: { $0.id == id }) else {
            throw NMRError("Missing solvent reference: " + id)
        }
        return value
    }

    private static func rejects(_ action: () throws -> Void, _ message: String) throws {
        var rejected = false
        do { try action() } catch { rejected = true }
        try Check.require(rejected, message)
    }

    private static func settle(_ w: Workbench) throws {
        let deadline = Date().addingTimeInterval(15)
        while w.busy && Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        try Check.require(!w.busy && w.error == nil, "solvent calibration host: \(w.error ?? "timeout")")
    }

    static func run() throws {
        // Independent coverage list: Mnova 17.0.1 default reference table, excluding TMS.
        // Provenance and extraction scope: docs/solvent-reference-data.md.
        let mnovaNames = [
            "Acetic Acid-d4", "Acetone-d6", "Acetonitrile-d3", "Benzene-d6", "Chloroform-d",
            "Cyclohexane-d12", "Deuterium Oxide", "N,N-Dimethylformamide-d7",
            "Dimethyl Sulfoxide-d6", "1,4-Dioxane-d8", "Ethanol-d6", "Methanol-d4",
            "Methylene Chloride-d2", "Pyridine-d5", "Tetrahydrofuran-d8", "Toluene-d8",
            "Trifluoroacetic Acid-d"
        ]
        let catalogIDs = Set(StudioReferences.reportChoices.map(\.id))
        try Check.require(catalogIDs.count == 22 && StudioReferences.reportChoices.count == 22,
                          "22 distinct selectable solvents, including separately installed TFA")
        let covered = mnovaNames.compactMap { StudioReferences.solventID($0) }
        try Check.require(covered.count == 17 && Set(covered).count == 17 && Set(covered).isSubset(of: catalogIDs),
                          "every Mnova default solvent resolves to a distinct selectable entry")
        try Check.require(ManualStandard.allCases.contains(.tms) && !catalogIDs.contains("tms"),
                          "TMS remains a reference standard rather than a sample solvent")

        // Detect collisions before dictionary insertion could hide one. Repeated spellings
        // within one solvent are harmless; the same normalized name across solvents is not.
        var owners = [String: Set<String>]()
        for s in SolventReferences.all {
            for name in s.names + [s.reportName] {
                owners[SolventReferences.key(name), default: []].insert(s.id)
                try Check.require(StudioReferences.solventID(name) == s.id, "alias resolves: " + name)
            }
        }
        for name in NRTFA.aliases + ["三氟乙酸"] {
            owners[SolventReferences.key(name), default: []].insert(NRTFA.defaultID)
            try Check.require(StudioReferences.solventID(name) == NRTFA.defaultID, "TFA alias resolves: " + name)
        }
        try Check.require(owners.values.allSatisfy { $0.count == 1 }, "no normalized cross-solvent alias conflicts")
        try Check.require(StudioReferences.solventID("<HFIP-d₂>") == "hfip-d2" &&
                          StudioReferences.solventID("CF₃CD₂OD") == "tfe-d3" &&
                          StudioReferences.solventID("CF3COOD") == "tfa-d" &&
                          StudioReferences.solventID("unlisted-solvent") == nil,
                          "Unicode, Bruker brackets and distinct fluorinated solvents")
        try Check.require(StudioReferences.matches(solventID: "hfip-d2", query: "六氟") &&
                          StudioReferences.matches(solventID: "tfe-d3", query: "三氟乙醇") &&
                          !StudioReferences.matches(solventID: "tfa-d", query: "三氟乙醇"),
                          "Chinese search distinguishes fluorinated alcohols from TFA")

        let targets = StudioReferences.targets
        try Check.require(Set(targets.map(\.id)).count == targets.count && targets.allSatisfy {
            $0.ppm.isFinite && !$0.source.isEmpty && !$0.site.isEmpty &&
                $0.solventID.map { catalogIDs.contains($0) } == true
        }, "reference IDs, provenance and solvent joins are valid")
        // Search is a substring match: D2O also occurs within CF3CD2OD. Check the
        // returned identity rather than requiring unrelated search hits to disappear.
        try Check.require(!targets.contains { $0.solventID == "d2o" && $0.nucleusKey == "13C" } &&
                          !SolventReferences.search("D₂O", nucleus: .carbon13).contains { $0.id == "d2o" } &&
                          SolventReferences.suggestion(brukerSOLVENT: "D₂O", nucleus: .carbon13) == nil &&
                          SolventReferences.suggestion(brukerSOLVENT: "D₂O", nucleus: .proton)?.id == "d2o",
                          "heavy water never provides a carbon reference")

        let hfip = try target("hfip-d2.proton.ch"), tfe = try target("tfe-d3.proton.ch2")
        let acid = try target(NRTFA.acid(NRTFA.defaultID))
        try Check.require(hfip.ppm == 4.41 && tfe.ppm == 3.88 && acid.ppm == 11.50 &&
                          hfip.solventID != tfe.solventID && tfe.solventID != acid.solventID,
                          "HFIP, TFE and TFA retain distinct identities and reference values")
        for value in [hfip, tfe] + targets.filter({ $0.nucleusKey == "13C" }) {
            try Check.require(value.center && !value.permits(.extremum) && !value.permits(.freeClick) &&
                              value.permits(.midpoint) && value.permits(.typed),
                              "multiplet center policy forbids using one peak component: " + value.id)
        }
        let exchangeIDs = ["hfip-d2.proton.oh", "tfe-d3.proton.oh", "cd3od.proton.oh",
                           "ethanol-d6.proton.oh", "isopropanol-d8.proton.oh",
                           "acetic-acid-d4.proton.acid", "d2o.proton.hdo", NRTFA.acid(NRTFA.defaultID)]
        for id in exchangeIDs {
            let value = try target(id)
            let scope = NRScope(spectrumID: "fixture", axisID: "axis", revision: 0, nucleus: .proton,
                                offsetPPM: 0, sampleSolventID: value.solventID, sampleSolventDisplay: value.solventDisplay)
            let pick = try NRPick.measure(.typed, typedDisplayed: value.ppm, offset: 0)
            try Check.require(value.conditionSensitive && !value.review.isEmpty, "exchange signal requires review: " + id)
            try rejects({ _ = try NRReferenceEdit(scope: scope, target: value, pick: pick, acknowledged: false) },
                        "unacknowledged exchange reference is rejected: " + id)
            _ = try NRReferenceEdit(scope: scope, target: value, pick: pick, acknowledged: true)
        }

        // Historic values intentionally differ from the newly consulted manufacturer chart.
        // A catalog extension must not silently retune an old saved reference.
        let oldCarbon = try target("cdcl3.carbon13.c")
        let oldTFE = try target("tfe-d3.carbon13.cf3")
        try Check.require(oldCarbon.ppm == 77.16 && oldTFE.ppm == 126.28,
                          "previously shipped reference IDs retain their published values")
        let savedTarget = try JSONDecoder().decode(NRTarget.self, from: JSONEncoder().encode(oldCarbon))
        try Check.require(savedTarget.id == oldCarbon.id && savedTarget.ppm == 77.16 &&
                          savedTarget.source == oldCarbon.source && savedTarget.site == oldCarbon.site,
                          "legacy reference snapshot preserves its value, source and site")

        for solvent in ExtendedSolventReferences.all {
            let dataset = Dataset(name: "report fixture", format: "CSV", input: .spectrum(Spectrum(ppm: [8, 0], real: [0, 0])),
                                  nucleus: .proton, solvent: solvent.name, observeMHz: 400)
            var spectrum = StudioReport.spectrum(dataset: dataset, id: UUID(), sampleID: UUID(), nucleus: .proton, rows: [])
            spectrum.rows = [NMRRow(id: UUID(), include: true, shift: .center(1), multiplicity: .s)]
            let text = NMRTextReport.preview(NMRReportDraft(spectra: [spectrum])).preview
            try Check.require(text.hasPrefix("¹H NMR (400 MHz, \(solvent.reportName))") &&
                              !text.contains(" · ") && !solvent.reportName.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) },
                              "new solvent uses a compact scientific report header: " + solvent.id)
        }

        // Exercise the actual host transaction and .nmrstudio persistence for an old and
        // a newly added target, including retained attribution and unchanged intensities.
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("reference.csv")
        try "ppm,intensity\n12,0\n8,2\n4,1\n0,0\n".write(to: input, atomically: true, encoding: .utf8)
        for id in ["cdcl3.proton.ch", "hfip-d2.proton.ch"] {
            let w = Workbench()
            w.load(input)
            try settle(w)
            let value = try target(id), observed = value.ppm + 0.08
            let intensities = w.spectrum.real, before = w.applied.offset
            let scope = w.referenceScope(nucleus: .proton)
            let pick = try NRPick.measure(.typed, typedDisplayed: observed, offset: before)
            let edit = try NRReferenceEdit(scope: scope, target: value, pick: pick, acknowledged: true)
            try w.applyReference(edit)
            try Check.require(abs(w.applied.offset - (before - 0.08)) < 1e-12 && w.spectrum.real == intensities &&
                              w.calibration?.reference.id == id && w.calibration?.reference.source == value.source,
                              "host applies additive calibration with exact source attribution: " + id)
            let path = directory.appendingPathComponent(id + ".nmrstudio")
            try w.saveProject(to: path)
            let reopened = Workbench()
            reopened.load(path)
            try settle(reopened)
            try Check.require(reopened.referenceEdit?.id == edit.id && reopened.referenceEdit?.target.ppm == value.ppm &&
                              reopened.referenceEdit?.target.source == value.source && reopened.calibration == w.calibration &&
                              reopened.applied.offset == w.applied.offset && reopened.spectrum.real == intensities,
                              "saved/reopened old and new calibrations preserve their snapshots: " + id)
        }
        print("Solvent catalog checks passed: 22 solvents, all 17 Mnova defaults, aliases, policy, reports and persistence")
    }
}
