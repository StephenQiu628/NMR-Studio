import AppKit
import PDFKit
import UniformTypeIdentifiers

@MainActor
enum StructureAssignmentCheck {
    private static func insist(_ condition: Bool, _ message: String) throws {
        if !condition { throw StructureAssignmentError("Structure check failed: " + message) }
    }

    private static func rejects(_ body: () throws -> Void, _ message: String) throws {
        var failed = false
        do { try body() } catch { failed = true }
        try insist(failed, message)
    }

    static func fixturePNG() throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw StructureAssignmentError("Unable to make structure image fixture")
        }
        guard let pixels = bitmap.bitmapData else { throw StructureAssignmentError("Unable to access fixture pixels") }
        pixels.initialize(repeating: 255, count: bitmap.bytesPerRow * 40)
        for y in 0..<40 {
            for x in 0..<80 where x == 40 || y == 20 {
                let offset = y * bitmap.bytesPerRow + x * 4
                pixels[offset] = 0; pixels[offset + 1] = 0; pixels[offset + 2] = 0
            }
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw StructureAssignmentError("Unable to encode structure image fixture")
        }
        return png
    }

    static func run() throws {
        let png = try fixturePNG()
        let asset = try StructureImageAsset(data: png, type: UTType.png.identifier)
        try insist(asset.size == CGSize(width: 80, height: 40), "image dimensions validated")
        guard let bitmap = NSBitmapImageRep(data: png),
              let tiff = bitmap.representation(using: .tiff, properties: [:]),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9]),
              let fixtureImage = NSImage(data: png), let page = PDFPage(image: fixtureImage) else {
            throw StructureAssignmentError("Unable to prepare image format fixtures")
        }
        let pdf = PDFDocument(); pdf.insert(page, at: 0)
        guard let pdfData = pdf.dataRepresentation() else { throw StructureAssignmentError("Unable to prepare PDF fixture") }
        _ = try StructureImageAsset(data: tiff, type: UTType.tiff.identifier)
        _ = try StructureImageAsset(data: jpeg, type: UTType.jpeg.identifier)
        _ = try StructureImageAsset(data: pdfData, type: UTType.pdf.identifier)
        try rejects({ _ = try StructureImageAsset(data: Data("not an image".utf8), type: UTType.png.identifier) }, "corrupt image rejected")
        try rejects({ _ = try StructureImageAsset(data: png, type: UTType.jpeg.identifier) }, "format spoof rejected")
        try rejects({ _ = try StructureImageAsset(data: Data(repeating: 0, count: StructureImageAsset.maximumBytes + 1), type: UTType.png.identifier) }, "oversized image rejected")

        // Named pasteboard leaves the user's general clipboard untouched.
        let board = NSPasteboard(name: NSPasteboard.Name("NMRStudio.StructureCheck." + UUID().uuidString))
        defer { board.releaseGlobally() }
        board.clearContents(); board.setData(png, forType: .png)
        let pasted = try StructureImageAsset.readPasteboard(board)
        try insist(pasted.data == png && pasted.type == UTType.png.identifier, "pasteboard lossless PNG import")
        board.setData(Data("broken PDF".utf8), forType: .pdf)
        try insist(try StructureImageAsset.readPasteboard(board).data == png, "invalid preferred flavor falls back to PNG")
        board.setData(pdfData, forType: .pdf)
        let vectorPaste = try StructureImageAsset.readPasteboard(board)
        try insist(vectorPaste.data == pdfData && vectorPaste.type == UTType.pdf.identifier, "pasteboard PDF preferred over raster")
        board.clearContents(); board.setData(tiff, forType: .tiff)
        try insist(try StructureImageAsset.readPasteboard(board).data == tiff, "pasteboard TIFF import")
        board.clearContents(); board.setString("ordinary text", forType: .string)
        try rejects({ _ = try StructureImageAsset.readPasteboard(board) }, "text-only clipboard rejected")

        var document = StructureAssignmentDocument()
        document.replaceImage(with: asset)
        let atom = StructureAtomLabel(label: "C1,\"A\"", x: 0.25, y: 0.75)
        document.labels = [atom]
        let oneD = StructurePeakReference(id: "trace-1:peak-2", label: "芳环\n信号", xPPM: 7.25, yPPM: nil, experiment: "¹H")
        let twoD = StructurePeakReference(id: "hsqc:cross-7", label: "H2/C2", xPPM: 4.15, yPPM: 61.2, experiment: "HSQC")
        try document.associate(oneD, with: atom.id)
        try document.associate(oneD, with: atom.id)
        try document.associate(twoD, with: atom.id)
        try insist(document.labels[0].peaks.count == 2, "duplicate association is idempotent")
        try document.validate()
        let reopened = try JSONDecoder().decode(StructureAssignmentDocument.self, from: JSONEncoder().encode(document))
        try reopened.validate()
        try insist(reopened == document && reopened.imageData == png, "image, placement and 1D/2D snapshots round-trip")
        let csv = document.csv()
        try insist(csv.contains("\"C1,\"\"A\"\"\"") && csv.contains("\"芳环\n信号\"") &&
                   csv.contains(",4.15,61.2,\"HSQC\"") && csv.contains("用户手工归属"),
                   "CSV quotes labels/newlines, keeps both axes and manual provenance")

        var invalid = document
        invalid.labels[0].x = 1.01
        try rejects({ try invalid.validate() }, "out-of-image coordinates rejected")
        invalid = document; invalid.labels[0].peaks[0].xPPM = .nan
        try rejects({ try invalid.validate() }, "nonfinite shift rejected")
        invalid = document; invalid.labels.append(invalid.labels[0])
        try rejects({ try invalid.validate() }, "duplicate atom ID rejected")
        invalid = document; invalid.imageData = nil
        try rejects({ try invalid.validate() }, "detached annotations rejected")

        let portrait = CGRect(x: 10, y: 20, width: 200, height: 300)
        let landscape = CGRect(x: 0, y: 0, width: 800, height: 200)
        for bounds in [portrait, landscape] {
            let rect = StructureImageGeometry.fittedRect(image: asset.size, bounds: bounds)
            let pixel = StructureImageGeometry.displayPoint(x: 0.25, y: 0.75, imageRect: rect)
            guard let normalized = StructureImageGeometry.normalizedPoint(pixel, imageRect: rect) else {
                throw StructureAssignmentError("Structure point fell outside fitted image")
            }
            try insist(abs(normalized.x - 0.25) < 1e-12 && abs(normalized.y - 0.75) < 1e-12,
                       "placement survives aspect-fit resizing")
            try insist(StructureImageGeometry.normalizedPoint(CGPoint(x: rect.minX - 1, y: rect.midY), imageRect: rect) == nil,
                       "letterbox margin cannot become an atom location")
        }
        document.replaceImage(with: asset)
        try insist(document.labels.isEmpty, "image replacement clears all position-dependent assignments")
        print("Structure assignment checks passed: image validation, named clipboard, geometry, manual links, CSV and persistence")
    }
}
