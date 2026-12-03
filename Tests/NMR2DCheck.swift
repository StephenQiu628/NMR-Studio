import Foundation

enum NMR2DCheck {
    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw NMRError("2D CHECK FAILED: " + message) }
    }
    private static func rejects(_ message: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw NMRError("2D CHECK FAILED: accepted " + message)
    }

    private static func parameters(si: Int, xdim: Int, indirect: Bool, type: Int = 0,
                                   order: Int = 0, nc: Int = 3, pulse: String = "hsqcetgp") -> String {
        """
        ##TITLE= Synthetic public test data; not an experiment
        ##$PPARMOD= 1
        ##$SI= \(si)
        ##$XDIM= \(xdim)
        ##$STSI= \(si)
        ##$STSR= 0
        ##$DTYPP= \(type)
        ##$BYTORDP= \(order)
        ##$NC_proc= \(nc)
        ##$SF= \(indirect ? 100 : 400)
        ##$SW_p= \(indirect ? 800 : 2400)
        ##$OFFSET= \(indirect ? 160 : 10)
        ##$AXNUC= <\(indirect ? "13C" : "1H")>
        ##$PULPROG= <\(pulse)>
        """
    }

    private static func binary(_ values: [Double], type: Int, order: Int) -> Data {
        var data = Data()
        for value in values {
            if type == 0 {
                var bits = order == 0 ? Int32(value).littleEndian : Int32(value).bigEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            } else {
                var bits = order == 0 ? value.bitPattern.littleEndian : value.bitPattern.bigEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
        }
        return data
    }

    static func run() throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("nmr-2d-test-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        let experiment = scratch.appendingPathComponent("7"), proc = experiment.appendingPathComponent("pdata/1")
        try fm.createDirectory(at: proc, withIntermediateDirectories: true)
        func text(_ value: String, _ url: URL) throws { try value.write(to: url, atomically: true, encoding: .utf8) }
        try text("##$PARMODE= 1\n##$PULPROG= <hsqcetgp>\n##$NUC1= <1H>\n##$SOLVENT= <TFA-d>\n", experiment.appendingPathComponent("acqus"))
        try text("##$NUC1= <13C>\n##$FnMODE= 6\n", experiment.appendingPathComponent("acqu2s"))
        try Data().write(to: experiment.appendingPathComponent("ser"))

        // Deliberately non-square matrix and unequal block edges. This literal
        // on-disk order is an independent fixture, not a copy of the read index formula.
        let tiles: [Double] = [
            -150, -149, -148, -50, -49, -48,
            -147, -146, -145, -47, -46, -45,
            50, 51, 52, 150, 151, 152,
            53, 54, 55, 153, 154, 155
        ]
        let rowMajor = (0..<4).flatMap { y in (0..<6).map { x in Double(100 * y + x - 150) } }
        func fixture(type: Int = 0, order: Int = 0, nc: Int = 3, values: [Double] = tiles,
                     xdim: Int = 3, ydim: Int = 2) throws {
            try text(parameters(si: 6, xdim: xdim, indirect: false, type: type, order: order, nc: nc), proc.appendingPathComponent("procs"))
            // NC_proc is applied from procs once, never multiplied per dimension.
            try text(parameters(si: 4, xdim: ydim, indirect: true, type: type, order: order, nc: 100), proc.appendingPathComponent("proc2s"))
            try binary(values, type: type, order: order).write(to: proc.appendingPathComponent("2rr"))
        }
        try fixture()
        for url in [experiment, experiment.appendingPathComponent("pdata"), proc,
                    proc.appendingPathComponent("2rr"), experiment.appendingPathComponent("ser")] {
            try require(Bruker2DReader.canOpen(url), "recognized input " + url.lastPathComponent)
            let s = try Bruker2DReader.read(url)
            try require(s.width == 6 && s.height == 4 && s.values == rowMajor.map { $0 * 8 }, "XDIM decoding, orientation and NC_proc")
            try require(s.x.ppm == [10, 9, 8, 7, 6, 5] && s.y.ppm == [160, 158, 156, 154], "F2 and F1 axis calibration uses SI, not SI-1")
            try require(s.x.nucleus == .proton && s.y.nucleus == .carbon13 && s.experiment == .hsqc && s.pulseProgram == "hsqcetgp", "HSQC acquisition and axes")
            try require(s.value(x: 4, y: 2) == 54 * 8 && s.maxAbs == 155 * 8, "signed matrix access")
            let restored = try JSONDecoder().decode(NMR2DSpectrum.self, from: JSONEncoder().encode(s))
            try restored.validate()
            try require(restored.values == s.values && restored.x == s.x && restored.y == s.y, "portable model round trip")
        }
        try rejects("sample root ambiguity") { _ = try Bruker2DReader.read(scratch) }
        try fixture(type: 2, order: 1, nc: -2, values: tiles.map { $0 + 0.125 })
        let floating = try Bruker2DReader.read(proc)
        try require(floating.values == rowMajor.map { ($0 + 0.125) / 4 }, "big-endian float64 retains signed fractions")
        try fixture(order: 1)
        try require(try Bruker2DReader.read(proc).values == rowMajor.map { $0 * 8 }, "big-endian int32")
        try fixture(values: rowMajor, xdim: 0, ydim: 0)
        try require(try Bruker2DReader.read(proc).values == rowMajor.map { $0 * 8 }, "XDIM zero means untiled")

        for (pulse, kind) in [("cosygpppqf", NMRExperimentKind.cosy), ("noesygpph", .noesy),
                              ("roesyetgp", .roesy), ("dipsi2etgpsi", .tocsy), ("hmqcgp", .hmqc),
                              ("hmbcgplpndqf", .hmbc), ("unknown", .unknown2D)] {
            try require(NMRExperimentKind.identify(pulseProgram: pulse, nucleus: .proton, dimensions: 2) == kind,
                        "pulse-program identification " + pulse)
        }
        try require(NMRExperimentKind.identify(pulseProgram: "dept135", nucleus: .carbon13, dimensions: 1) == .dept &&
                    NMRExperimentKind.identify(pulseProgram: "jmod", nucleus: .carbon13, dimensions: 1) == .apt &&
                    NMRExperimentKind.identify(pulseProgram: "zgpg", nucleus: .carbon13, dimensions: 1) == .carbon13,
                    "ordinary carbon spectrum is not mistaken for DEPT/APT")
        for kind in [NMRExperimentKind.cosy, .hsqc, .noesy] { try NMR2DSpectrum.demo(kind).validate() }
        try require(NMR2DSpectrum.demo(.noesy).values.contains { $0 < 0 }, "NOESY demo exercises negative contours")

        try fixture()
        let original = try Data(contentsOf: proc.appendingPathComponent("2rr"))
        try original.dropLast().write(to: proc.appendingPathComponent("2rr"))
        try rejects("truncated matrix") { _ = try Bruker2DReader.read(proc) }
        try (original + Data([0, 0, 0, 0])).write(to: proc.appendingPathComponent("2rr"))
        try rejects("extra dimension or mismatched file size") { _ = try Bruker2DReader.read(proc) }
        try fixture(type: 2, values: [Double.nan] + Array(tiles.dropFirst()))
        try rejects("NaN intensity") { _ = try Bruker2DReader.read(proc) }
        try fixture(nc: 1023)
        try rejects("scaled intensity overflow") { _ = try Bruker2DReader.read(proc) }
        for change in ["##$SI= 999999999999999999999999", "##$XDIM= 4", "##$STSR= 2", "##$STSI= 3",
                       "##$BYTORDP= 9", "##$DTYPP= 1", "##$SF= 0", "##$OFFSET= nan", "##$PPARMOD= 2"] {
            try fixture()
            try text(parameters(si: 6, xdim: 3, indirect: false) + "\n" + change + "\n", proc.appendingPathComponent("procs"))
            try rejects(change) { _ = try Bruker2DReader.read(proc) }
        }
        try fixture()
        try text("##$SI= 4", proc.appendingPathComponent("proc3s"))
        try rejects("3D processing directory") { _ = try Bruker2DReader.read(proc) }
        try fm.removeItem(at: proc.appendingPathComponent("proc3s"))
        try fm.removeItem(at: proc.appendingPathComponent("2rr"))
        try rejects("raw ser without processed plane") { _ = try Bruker2DReader.read(experiment.appendingPathComponent("ser")) }
        let projection = experiment.appendingPathComponent("pdata/1000")
        try fm.createDirectory(at: projection, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 24).write(to: projection.appendingPathComponent("1r"))
        try text("##$PPARMOD= 0\n##$SI= 6", projection.appendingPathComponent("procs"))
        try require(!Bruker2DReader.canOpen(projection) && !Bruker2DReader.canOpen(projection.appendingPathComponent("1r")), "1D projections remain 1D")

        // Opt-in read-only check; private experimental data never enters the repository.
        if let path = ProcessInfo.processInfo.environment["NMRSTUDIO_2D_FIXTURE"], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            let actual = try Bruker2DReader.read(url)
            try actual.validate()
            try require(actual.experiment == .hsqc && actual.x.nucleus == .proton && actual.y.nucleus == .carbon13 &&
                        actual.width == 1024 && actual.height == 1024 && actual.maxAbs > 0,
                        "provided measured HSQC identity and dimensions")
            print("PASS read-only measured HSQC: \(actual.width) × \(actual.height), F2 \(actual.x.range), F1 \(actual.y.range)")
        }
        print("PASS 2D core: XDIM, signed endian decoding, scale, axes, routing, experiment identification, malformed inputs")
    }
}
