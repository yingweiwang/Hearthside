//
// ArchiveInsightExtractor.swift
// bitchat
//
// On-device photo and document indexing. Vision (classification, OCR, faces,
// feature prints) and ImageIO EXIF stay on the phone. GPS is stored only as
// coordinates from the file. There is no network place lookup.
//
// People are not named. Feature prints are handed to FaceIdentityClustering,
// which is unnamed until a later clustering pass.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Foundation
import HearthsideArchive
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(Vision)
import Vision
#endif
#if canImport(PDFKit)
import PDFKit
#endif

enum ArchiveInsightExtractor {
    static let faces = UnnamedFaceStore()

    static func document(from record: FamilyArchiveRecord) -> ArchiveSearchDocument {
        var recognized = ""
        var tags: [String] = []
        var place = ""
        var created = record.timestampMs
        let mime = record.mimeType?.lowercased() ?? ""
        let isPhoto = record.kind == .photo || mime.hasPrefix("image/")
        let isPDF = mime == "application/pdf" || (record.fileName ?? "").lowercased().hasSuffix(".pdf")

        if isPhoto, let bytes = record.fileBytes {
            let photo = PhotoInsights.read(bytes)
            tags = photo.tags
            recognized = photo.ocr
            place = photo.place
            if let taken = photo.capturedAtMs { created = taken }
            if let print = photo.featurePrint {
                faces.observe(FaceObservationNote(
                    groupID: record.familyID,
                    messageID: record.messageID,
                    featurePrint: print
                ))
            }
        } else if isPDF, let bytes = record.fileBytes {
            recognized = PDFText.read(bytes)
        } else if mime.hasPrefix("text/"), let bytes = record.fileBytes, let text = String(data: bytes, encoding: .utf8) {
            recognized = text
        }

        let caption = mediaCaption(record.text)
        let kind = archiveKind(record.kind, isPhoto: isPhoto, isPDF: isPDF)
        let body = [caption, recognized, tags.joined(separator: " "), record.senderNickname, place]
            .joined(separator: " ")
        return ArchiveSearchDocument(
            groupID: record.familyID,
            messageID: record.messageID,
            kind: kind,
            sender: record.senderNickname,
            createdAtMs: created,
            place: place,
            caption: caption,
            recognizedText: recognized,
            tags: tags,
            embedding: ArchiveEmbeddings.embed(body)
        )
    }

    private static func mediaCaption(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[bitchat-media:") { return "" }
        if trimmed.hasPrefix("[image] ") || trimmed.hasPrefix("[file] ") || trimmed.hasPrefix("[voice] ") {
            return ""
        }
        return trimmed
    }

    private static func archiveKind(_ kind: FamilyArchiveKind, isPhoto: Bool, isPDF: Bool) -> ArchiveItemKind {
        if isPhoto || kind == .photo { return .photo }
        if isPDF || kind == .document { return .document }
        return .chat
    }
}

private struct PhotoInsights {
    var tags: [String] = []
    var ocr = ""
    var place = ""
    var capturedAtMs: UInt64?
    var featurePrint: Data?

    static func read(_ bytes: Data) -> PhotoInsights {
        var insights = PhotoInsights()
        #if canImport(ImageIO)
        insights.capturedAtMs = ImageMetadata.capturedAtMs(bytes)
        insights.place = ImageMetadata.coordinateLabel(bytes) ?? ""
        #endif
        #if canImport(Vision)
        insights.tags = VisionReads.tags(bytes)
        insights.ocr = VisionReads.ocr(bytes)
        insights.featurePrint = VisionReads.featurePrint(bytes)
        _ = VisionReads.faceCount(bytes)
        #endif
        return insights
    }
}

#if canImport(ImageIO)
private enum ImageMetadata {
    static func capturedAtMs(_ bytes: Data) -> UInt64? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let stamp = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = formatter.date(from: stamp) else { return nil }
        return UInt64(date.timeIntervalSince1970 * 1000)
    }

    static func coordinateLabel(_ bytes: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let latitude = gps[kCGImagePropertyGPSLatitude] as? Double,
              let longitude = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        let latRef = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -1.0 : 1.0
        let lonRef = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -1.0 : 1.0
        return String(format: "%.2f, %.2f", latitude * latRef, longitude * lonRef)
    }
}
#endif

#if canImport(Vision)
private enum VisionReads {
    static func tags(_ bytes: Data) -> [String] {
        let request = VNClassifyImageRequest()
        guard perform(request, bytes: bytes) else { return [] }
        return (request.results ?? [])
            .filter { $0.confidence > 0.5 }
            .prefix(8)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    static func ocr(_ bytes: Data) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        guard perform(request, bytes: bytes) else { return "" }
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }

    static func faceCount(_ bytes: Data) -> Int {
        let request = VNDetectFaceRectanglesRequest()
        guard perform(request, bytes: bytes) else { return 0 }
        return request.results?.count ?? 0
    }

    static func featurePrint(_ bytes: Data) -> Data? {
        let request = VNGenerateImageFeaturePrintRequest()
        guard perform(request, bytes: bytes),
              let observation = request.results?.first as? VNFeaturePrintObservation else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: observation, requiringSecureCoding: true)
    }

    private static func perform<T: VNRequest>(_ request: T, bytes: Data) -> Bool {
        let handler = VNImageRequestHandler(data: bytes, options: [:])
        do {
            try handler.perform([request])
            return true
        } catch {
            return false
        }
    }
}
#endif

#if canImport(PDFKit)
private enum PDFText {
    static func read(_ bytes: Data) -> String {
        PDFDocument(data: bytes)?.string ?? ""
    }
}
#endif
