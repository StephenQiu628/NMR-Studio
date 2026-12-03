import Foundation

enum CarbonEditingCheck {
    static func run() throws {
        func require(_ value: Bool, _ label: String) throws { if !value { throw NMRError("Carbon editing: " + label) } }
        var settings = CarbonEditingSettings.inferred(from: "dept135")
        try require(settings.mode == .dept135 && !settings.phaseConfirmed, "inference never confirms phase")
        try require(settings.candidate(for: 1) == "待确认实验与相位", "no classification before confirmation")
        settings.phaseConfirmed = true
        try require(settings.candidate(for: 1) == "CH / CH₃" && settings.candidate(for: -1) == "CH₂", "DEPT-135 signed interpretation")
        settings.invertConvention = true
        try require(settings.candidate(for: -1) == "CH / CH₃" && settings.candidate(for: 1) == "CH₂", "phase convention is explicit")
        try require(CarbonEditingSettings.inferred(from: "deptsp").mode == .unspecified, "generic dept does not imply 135")
        try require(CarbonEditingSettings.inferred(from: "zgpg").mode == .unspecified, "ordinary carbon is not DEPT")
        let n = 512
        let ppm = (0..<n).map { 200 - Double($0) * 200 / Double(n) }
        let signed = (0..<n).map { i -> Double in
            let a = Double(i - 128) / 2, b = Double(i - 384) / 2
            return 1 / (1 + a*a) - 0.7 / (1 + b*b)
        }
        let spectrum = Spectrum(ppm: ppm, real: signed, imag: Array(repeating: 0, count: n))
        let dataset = Dataset(name: "synthetic DEPT", format: "processed", input: .spectrum(spectrum), nucleus: .carbon13, pulseProgram: "dept135")
        let replay = try runProcessing(dataset, Settings())
        try require(replay.spectrum.real == signed, "processed DEPT replay preserves signed values")
        var rejected = false
        do { _ = try runProcessing(dataset, Settings(), action: .phaseOnly) } catch { rejected = true }
        try require(rejected, "generic all-positive phase estimator blocked")
        var phase = Settings(); phase.p0 = 180
        let manuallyPhased = try runProcessing(dataset, phase)
        try require(zip(manuallyPhased.spectrum.real, signed).allSatisfy { abs($0 + $1) < 1e-10 }, "manual phase still works")
        let project = try StudioProject(dataset: dataset, settings: Settings(), marks: [], window: spectrum.range, carbonEditing: settings)
        let data = try PropertyListEncoder().encode(project)
        let saved = try PropertyListDecoder().decode(StudioProject.self, from: data)
        try require(saved.dataset.pulseProgram == "dept135" && saved.carbonEditing == settings, "experiment and options persist")
        var legacy = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        legacy["version"] = 4; legacy.removeValue(forKey: "carbonEditing"); legacy.removeValue(forKey: "structureAssignments")
        var legacyDataset = legacy["dataset"] as! [String: Any]; legacyDataset.removeValue(forKey: "pulseProgram"); legacy["dataset"] = legacyDataset
        let oldData = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
        let old = try PropertyListDecoder().decode(StudioProject.self, from: oldData)
        try require(old.carbonEditing == nil && old.structureAssignments == nil && old.dataset.pulseProgram == nil, "version 4 fields remain compatible")
        print("PASS DEPT/APT experiment, signed phases, project compatibility")
    }
}
