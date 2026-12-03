import AppKit

@MainActor
enum AssignmentIntegrationCheck {
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NMRError("Assignment integration: " + message) }
    }

    private static func settle(_ workspace: Workbench) throws {
        let deadline = Date().addingTimeInterval(20)
        while workspace.busy && Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        try require(!workspace.busy && workspace.error == nil,
                    "host operation failed: \(workspace.error ?? "timeout")")
    }

    static func run() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let w = Workbench()
        w.select(.peak, region: 4.09...4.15)
        guard let mark = w.marks.first(where: \.isPeak), let groups = w.peakWorkspace else {
            throw NMRError("Assignment integration: missing demo mark or peak workspace")
        }
        let maximum = w.spectrum.real.map(abs).max() ?? 1
        try groups.commit(NMRRawBox(ppm: NMRSpan(2.0, 2.1), intensity: NMRSpan(-maximum * 2, maximum * 2)),
                          clipped: false)
        guard let group = groups.file.groups.first else { throw NMRError("Missing test peak group") }
        let markID = w.spectrumID.uuidString + ":mark:" + mark.id.uuidString
        let groupID = w.spectrumID.uuidString + ":group:" + group.id.uuidString
        let available = w.availableStructurePeaks
        guard let markPeak = available.first(where: { $0.id == markID }),
              let groupPeak = available.first(where: { $0.id == groupID }) else {
            throw NMRError("Assignment integration: valid marks and groups must be offered")
        }
        try require(markPeak.xPPM == mark.lo + w.applied.offset && markPeak.yPPM == nil &&
                    markPeak.experiment == w.dataset.experimentKind.title, "1D peak coordinates and experiment")
        let componentRefs = w.availableCarbonPeaks.filter { $0.id.hasPrefix(groupID + ":line:") }
        try require(componentRefs.count == group.analysis.components.count && componentRefs.allSatisfy { ref in
            group.analysis.components.contains { $0.ppm + w.applied.offset == ref.xPPM }
        }, "carbon editing uses actual group components, not a reported range center")

        var assignment = StructureAssignmentDocument()
        assignment.replaceImage(with: try StructureImageAsset(data: StructureAssignmentCheck.fixturePNG(), type: "public.png"))
        assignment.labels = [StructureAtomLabel(label: "H2", x: 0.25, y: 0.5, peaks: [markPeak, groupPeak])]
        let before = w.journal.history.count
        w.setStructureAssignments(assignment)
        try require(w.structureAssignments == assignment && w.dirty && w.journal.history.count == before + 1,
                    "one assignment change creates an undoable dirty edit")
        w.setStructureAssignments(assignment)
        try require(w.journal.history.count == before + 1, "identical assignment is a no-op")
        var invalid = assignment
        invalid.labels[0].x = 1.1
        w.setStructureAssignments(invalid)
        try require(w.structureAssignments == assignment && w.error != nil && w.journal.history.count == before + 1,
                    "invalid assignments never reach history or the document")
        w.error = nil

        var changed = assignment
        changed.labels[0].label = "H2 / CH2"
        let dept = CarbonEditingSettings(mode: .dept135, invertConvention: true, phaseConfirmed: true)
        let defaultCarbon = w.carbonEditing
        w.busy = true
        w.setStructureAssignments(changed); w.setCarbonEditing(dept)
        w.busy = false
        try require(w.structureAssignments == assignment && w.carbonEditing == defaultCarbon,
                    "busy host rejects structure and carbon edits")
        w.settings.offset += 0.2
        w.setStructureAssignments(changed); w.setCarbonEditing(dept)
        try require(w.structureAssignments == assignment && w.carbonEditing == defaultCarbon,
                    "unapplied processing draft rejects structure and carbon edits")
        w.settings = w.applied

        w.undo(); try settle(w)
        try require(w.structureAssignments == StructureAssignmentDocument(), "undo restores previous structure document")
        w.redo(); try settle(w)
        try require(w.structureAssignments == assignment, "redo restores image and manual associations")
        w.setCarbonEditing(dept)
        var pendingDept = dept
        pendingDept.phaseConfirmed = false
        try require(w.carbonEditing == pendingDept, "choosing a DEPT mode requires a separate phase confirmation")
        w.undo(); try settle(w)
        try require(w.carbonEditing == defaultCarbon && w.structureAssignments == assignment,
                    "DEPT undo leaves structure association intact")
        w.redo(); try settle(w)
        try require(w.carbonEditing == pendingDept, "DEPT redo preserves the pending confirmation")
        w.setCarbonEditing(dept)
        try require(w.carbonEditing == dept, "separate confirmation commits against the selected convention")
        w.undo(); try settle(w)
        try require(w.carbonEditing == pendingDept, "undo of confirmation retains the selected DEPT mode")
        w.redo(); try settle(w)
        try require(w.carbonEditing == dept, "redo restores an explicit phase confirmation")
        var reversedConvention = dept
        reversedConvention.invertConvention.toggle()
        w.setCarbonEditing(reversedConvention)
        try require(!w.carbonEditing.phaseConfirmed, "changing the sign convention invalidates the previous confirmation")
        w.undo(); try settle(w)
        try require(w.carbonEditing == dept, "undo restores the confirmed sign convention")

        let file = directory.appendingPathComponent("assignments.nmrstudio")
        try require(w.save(destination: file) && !w.dirty, "assignment and DEPT save updates dirty marker")
        let project = try StudioProject.load(from: file)
        try require(project.structureAssignments == assignment && project.carbonEditing == dept,
                    "project serialization preserves structure and DEPT state")
        let loaded = Workbench()
        loaded.load(file); try settle(loaded)
        try require(loaded.structureAssignments == assignment && loaded.carbonEditing == dept &&
                    loaded.spectrumID == w.spectrumID && loaded.availableStructurePeaks.contains(where: { $0.id == markID }),
                    "reopened host restores state and stable peak identities")

        var shifted = loaded.applied
        shifted.offset += 0.5
        loaded.apply(shifted); try settle(loaded)
        try require(loaded.availableStructurePeaks.first(where: { $0.id == markID })?.xPPM == markPeak.xPPM + 0.5 &&
                    loaded.currentStructureAssignments == assignment && loaded.carbonEditing == dept,
                    "reference-only change preserves association-time ppm and the confirmed sign convention")

        let beforePhase = loaded.applied
        let beforeSignal = loaded.spectrum.real
        var invertedPhase = beforePhase
        invertedPhase.p0 += 180
        loaded.apply(invertedPhase); try settle(loaded)
        try require(loaded.applied.p0 == invertedPhase.p0 && loaded.spectrum.real != beforeSignal &&
                    !loaded.carbonEditing.phaseConfirmed && loaded.currentStructureAssignments == assignment,
                    "actual phase change invalidates carbon confirmation without rewriting manual peak associations")
        try require(loaded.carbonEditing.candidate(for: 1) == "待确认实验与相位",
                    "phase-edited spectra cannot display carbon type candidates under an old confirmation")
        loaded.undo(); try settle(loaded)
        try require(loaded.applied == beforePhase && loaded.spectrum.real == beforeSignal && loaded.carbonEditing == dept,
                    "phase undo restores the matching spectrum and its previous confirmation together")
        loaded.redo(); try settle(loaded)
        try require(loaded.applied.p0 == invertedPhase.p0 && !loaded.carbonEditing.phaseConfirmed,
                    "phase redo reinstates the unconfirmed state")
        loaded.undo(); try settle(loaded)
        try require(loaded.carbonEditing == dept, "restored phase is confirmed before persistence checks")
        loaded.delete(mark)
        try require(!loaded.availableStructurePeaks.contains(where: { $0.id == markID }) &&
                    loaded.currentStructureAssignments == assignment,
                    "deleting a source peak preserves the manually linked snapshot")
        try loaded.saveProject(to: file)
        let afterShift = try StudioProject.load(from: file)
        try require(afterShift.structureAssignments == assignment && afterShift.carbonEditing == dept,
                    "save does not silently rewrite linked ppm after calibration or deletion")

        if let currentGroups = loaded.peakWorkspace {
            let old = currentGroups.trace
            let changedShape = try NMRSpectrum1D(spectrumID: old.stamp.spectrumID, shapeRevision: "integration-test-new-shape",
                                                nucleus: old.stamp.nucleus, observedMHz: old.stamp.observedMHz,
                                                originPPM: old.ppm, phasedReal: old.real.map { $0 * 2 })
            try currentGroups.install(changedShape, referenceDelta: loaded.applied.offset)
            try require(!loaded.availableStructurePeaks.contains(where: { $0.id == groupID }) &&
                        !loaded.availableCarbonPeaks.contains(where: { $0.id.hasPrefix(groupID + ":line:") }),
                        "stale groups are not offered for new structural or carbon assignments")
        }
        print("Assignment integration checks passed: stable peaks, manual snapshots, save/reopen, undo/redo and DEPT options")
    }
}
