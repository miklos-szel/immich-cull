import Foundation

/// Subset of EXIF data used by cleanup heuristics, Similar Photos cards, and
/// the photo info inspector.
struct AssetExif: Codable, Hashable, Sendable {
    let make: String?
    let model: String?
    let lensModel: String?
    let exifImageWidth: Int?
    let exifImageHeight: Int?
    let fNumber: Double?
    let exposureTime: String?
    let iso: Int?
    let focalLength: Double?
    let city: String?
    let country: String?
    /// The original file's size; how exact duplicates are told apart.
    var fileSizeInByte: Int64?

    init(make: String? = nil, model: String? = nil, lensModel: String? = nil,
         exifImageWidth: Int? = nil, exifImageHeight: Int? = nil,
         fNumber: Double? = nil, exposureTime: String? = nil,
         iso: Int? = nil, focalLength: Double? = nil,
         city: String? = nil, country: String? = nil,
         fileSizeInByte: Int64? = nil) {
        self.make = make
        self.model = model
        self.lensModel = lensModel
        self.exifImageWidth = exifImageWidth
        self.exifImageHeight = exifImageHeight
        self.fNumber = fNumber
        self.exposureTime = exposureTime
        self.iso = iso
        self.focalLength = focalLength
        self.city = city
        self.country = country
        self.fileSizeInByte = fileSizeInByte
    }

    var dimensionsText: String? {
        guard let w = exifImageWidth, let h = exifImageHeight, w > 0, h > 0 else { return nil }
        return "\(w) × \(h)"
    }

    var cameraSummary: String? {
        let parts = [make, model]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        if parts.count == 2, parts[1].localizedCaseInsensitiveContains(parts[0]) {
            return parts[1]
        }
        return parts.joined(separator: " ")
    }

    var exposureSummary: String? {
        var parts: [String] = []
        if let focalLength {
            parts.append(String(format: "%.0fmm", focalLength))
        }
        if let fNumber {
            parts.append(String(format: "ƒ/%.1f", fNumber))
        }
        if let exposureTime, !exposureTime.isEmpty {
            parts.append("\(exposureTime)s")
        }
        if let iso {
            parts.append("ISO \(iso)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var locationSummary: String? {
        let parts = [city, country]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
