//
// FamilyDocumentPolicy.swift
// bitchat
//
// Shared rules for family document attachments. Bytes travel the same way as
// group photos: AES-GCM via Blossom, descriptor inside the group envelope.
// The on-device archive keeps a copy so a later relay deletion does not
// erase the file.
//
// Files up to 1 MB still use Blossom when someone in the group is not on the
// same Wi-Fi. When a member is on the local network, documents up to 32 MB
// go straight over that link. Photos are still compressed before they are
// packetized. A one-person group has no peer, so it keeps the 1 MB cap.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import Foundation
import UniformTypeIdentifiers

enum FamilyDocumentPolicy {
    static let maxBytes = FileTransferLimits.maxPayloadBytes

    static let contentTypes: [UTType] = [
        .pdf, .plainText, .rtf, .image, .data
    ]

    static func sanitizedFileName(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let cleaned = base.unicodeScalars.filter { scalar in
            scalar.value >= 32 && "\\/:*?\"<>|".unicodeScalars.contains(scalar) == false
        }
        let name = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "document" }
        return String(name.prefix(120))
    }

    static func mimeType(for fileName: String) -> String {
        switch URL(fileURLWithPath: fileName).pathExtension.lowercased() {
        case "pdf":
            return "application/pdf"
        case "txt", "text", "md", "markdown":
            return "text/plain"
        case "rtf":
            return "text/rtf"
        case "png":
            return "image/png"
        case "jpg", "jpeg":
            return "image/jpeg"
        case "gif":
            return "image/gif"
        case "heic":
            return "image/heic"
        case "doc":
            return "application/msword"
        case "docx":
            return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        default:
            return "application/octet-stream"
        }
    }
}
