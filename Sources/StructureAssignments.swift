import Foundation
import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct StructureAssignmentError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A saved observation, not an automatically inferred atom assignment.
struct StructurePeakReference: Identifiable, Codable, Equatable {
    var id: String
    var label: String
    var xPPM: Double
    var yPPM: Double?
    var experiment: String

    var displayName: String {
        let x = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), xPPM)
        let coordinates = yPPM.map {
            x + " / " + String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0)
        } ?? x
        return "\(label) · \(coordinates) ppm · \(experiment)"
    }

    func validate() throws {
        guard !id.isEmpty, id.count <= 512, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              label.count <= 256, experiment.count <= 128, xPPM.isFinite,
              yPPM.map(\.isFinite) ?? true else {
            throw StructureAssignmentError("谱峰关联包含无效名称或坐标。")
        }
    }
}

struct StructureAtomLabel: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var label: String
    /// Coordinates relative to the image, from its upper-left corner.
    var x: Double
    var y: Double
    var peaks: [StructurePeakReference] = []

    func validate() throws {
        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, label.count <= 80,
              x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y),
              peaks.count <= 1000, Set(peaks.map(\.id)).count == peaks.count else {
            throw StructureAssignmentError("结构标记需有名称、有效位置，且不能重复关联同一谱峰。")
        }
        for peak in peaks { try peak.validate() }
    }
}

struct StructureAssignmentDocument: Codable, Equatable {
    var imageData: Data? = nil
    var imageType: String? = nil
    var labels: [StructureAtomLabel] = []
    init() {}

    func validate() throws {
        guard labels.count <= 1000, Set(labels.map(\.id)).count == labels.count else {
            throw StructureAssignmentError("结构标记数量过多或标识重复。")
        }
        if let data = imageData {
            guard let type = imageType else { throw StructureAssignmentError("结构图片缺少格式信息。") }
            _ = try StructureImageAsset(data: data, type: type)
        } else if imageType != nil || !labels.isEmpty {
            throw StructureAssignmentError("结构图片缺失，不能保留脱离图片的标记。")
        }
        for label in labels { try label.validate() }
    }

    /// Image replacement clears location-dependent assignments explicitly.
    mutating func replaceImage(with asset: StructureImageAsset) {
        imageData = asset.data
        imageType = asset.type
        labels.removeAll()
    }

    mutating func associate(_ peak: StructurePeakReference, with atomID: UUID) throws {
        try peak.validate()
        guard let index = labels.firstIndex(where: { $0.id == atomID }) else {
            throw StructureAssignmentError("请选择结构上的标记。")
        }
        guard !labels[index].peaks.contains(where: { $0.id == peak.id }) else { return }
        guard labels[index].peaks.count < 1000 else { throw StructureAssignmentError("此标记的关联数量已达上限。") }
        labels[index].peaks.append(peak)
    }

    func csv() -> String {
        func quoted(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func number(_ value: Double) -> String { String(format: "%.9g", locale: Locale(identifier: "en_US_POSIX"), value) }
        var rows = ["结构标记,图上X,图上Y,谱峰名称,F2或一维ppm,F1ppm,实验类型,谱峰ID,归属方式"]
        for atom in labels {
            let fixed = [quoted(atom.label), number(atom.x), number(atom.y)]
            if atom.peaks.isEmpty {
                rows.append((fixed + ["", "", "", "", "", quoted("用户手工标记，未关联谱峰")]).joined(separator: ","))
            } else {
                for peak in atom.peaks {
                    rows.append((fixed + [quoted(peak.label), number(peak.xPPM), peak.yPPM.map(number) ?? "",
                                          quoted(peak.experiment), quoted(peak.id), quoted("用户手工归属")]).joined(separator: ","))
                }
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

/// Keeps the original embedded PNG/JPEG/TIFF/PDF bytes. PDF display uses page 1.
struct StructureImageAsset {
    static let maximumBytes = 16 * 1024 * 1024
    static let maximumDimension = 8192.0
    static let maximumPixels = 32_000_000.0
    static let supportedTypes = [UTType.pdf.identifier, UTType.png.identifier, UTType.jpeg.identifier, UTType.tiff.identifier]
    let data: Data
    let type: String
    let size: CGSize

    init(data: Data, type: String) throws {
        guard !data.isEmpty, data.count <= Self.maximumBytes, Self.supportedTypes.contains(type) else {
            throw StructureAssignmentError("请使用不超过 16 MB 的 PNG、JPEG、TIFF 或 PDF 结构图。")
        }
        let dimensions: CGSize
        if type == UTType.pdf.identifier {
            guard data.starts(with: Data("%PDF-".utf8)), let pdf = PDFDocument(data: data), !pdf.isLocked,
                  let page = pdf.page(at: 0) else { throw StructureAssignmentError("无法读取该 PDF 的第一页。") }
            dimensions = page.bounds(for: .mediaBox).size
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let detectedType = CGImageSourceGetType(source) as String?, detectedType == type,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
                throw StructureAssignmentError("图片格式或内容无效。")
            }
            dimensions = CGSize(width: width.doubleValue, height: height.doubleValue)
        }
        guard dimensions.width.isFinite, dimensions.height.isFinite, dimensions.width > 0, dimensions.height > 0,
              dimensions.width <= Self.maximumDimension, dimensions.height <= Self.maximumDimension,
              dimensions.width * dimensions.height <= Self.maximumPixels else {
            throw StructureAssignmentError("图片尺寸过大或无效，请缩小后导入（最长边 8192，最多 3200 万像素）。")
        }
        guard let image = NSImage(data: data), image.isValid else { throw StructureAssignmentError("无法显示此结构图片。") }
        self.data = data; self.type = type; self.size = dimensions
    }

    static func read(_ url: URL) throws -> StructureImageAsset {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maximumBytes else {
            throw StructureAssignmentError("请导入不超过 16 MB 的结构图片文件。")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let type: String
        if data.starts(with: Data("%PDF-".utf8)) { type = UTType.pdf.identifier }
        else if let source = CGImageSourceCreateWithData(data as CFData, nil), let raw = CGImageSourceGetType(source) {
            type = raw as String
        } else { throw StructureAssignmentError("请选择 PNG、JPEG、TIFF 或 PDF 图片。") }
        return try StructureImageAsset(data: data, type: type)
    }

    @MainActor static func readPasteboard(_ pasteboard: NSPasteboard = .general) throws -> StructureImageAsset {
        // Prefer a vector PDF supplied by ChemDraw, followed by lossless images.
        let types: [NSPasteboard.PasteboardType] = [.pdf, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]
        var decodingError: Error?
        for type in types {
            if let data = pasteboard.data(forType: type), !data.isEmpty {
                do { return try StructureImageAsset(data: data, type: type.rawValue) }
                catch { decodingError = error }
            }
        }
        if let decodingError { throw decodingError }
        throw StructureAssignmentError("剪贴板没有可显示的结构图。请在 ChemDraw 复制图形，或导出 PDF／PNG 后导入。")
    }
}

enum StructureImageGeometry {
    static func fittedRect(image: CGSize, bounds: CGRect) -> CGRect {
        guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / image.width, bounds.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    static func normalizedPoint(_ point: CGPoint, imageRect: CGRect) -> CGPoint? {
        guard imageRect.width > 0, imageRect.height > 0, imageRect.contains(point) else { return nil }
        return CGPoint(x: (point.x - imageRect.minX) / imageRect.width, y: (point.y - imageRect.minY) / imageRect.height)
    }

    static func displayPoint(x: Double, y: Double, imageRect: CGRect) -> CGPoint {
        CGPoint(x: imageRect.minX + x * imageRect.width, y: imageRect.minY + y * imageRect.height)
    }
}
