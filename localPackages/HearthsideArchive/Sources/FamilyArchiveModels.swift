//
// FamilyArchiveModels.swift
// bitchat
//
// Durable family history is keyed by the group message ID. The content hash
// covers who said what and when. A separate file hash covers photo or
// document bytes, so two phones can see that one of them still needs the
// file even when the chat text already matches.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Crypto
import Foundation

enum FamilyArchiveCrypto {
    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }
}

public enum FamilyArchiveKind: UInt8, Codable, Equatable, Sendable {
    case text = 1
    case photo = 2
    case document = 3
    case other = 4

    public static func infer(text: String, mimeType: String?, fileBytes: Data?) -> FamilyArchiveKind {
        if let mime = mimeType?.lowercased() {
            if mime.hasPrefix("image/") { return .photo }
            if mime.hasPrefix("audio/") { return .other }
            if fileBytes != nil { return .document }
        }
        // Marker prefix only. Full descriptor parsing stays in the app, which
        // knows the Blossom media format.
        if text.contains("[bitchat-media:v1:") {
            return .document
        }
        return .text
    }
}

public struct FamilyArchiveManifestEntry: Codable, Equatable, Hashable, Sendable {
    let messageID: String
    let contentHash: Data
    let fileHash: Data?
    let timestampMs: UInt64

    func matchesIdentity(of other: FamilyArchiveManifestEntry) -> Bool {
        messageID == other.messageID && contentHash == other.contentHash
    }
}

public struct FamilyArchiveRecord: Codable, Equatable, Sendable {
    public let familyID: Data
    public let messageID: String
    public var timestampMs: UInt64
    public var senderFingerprint: String
    public var senderNickname: String
    public var kind: FamilyArchiveKind
    /// Chat text. For photos and documents this is the encrypted-media marker.
    public var text: String
    public var fileName: String?
    public var mimeType: String?
    public var fileBytes: Data?
    /// Lowercase SHA-256 of decrypted media, when the chat text is a media marker.
    public var plainSHA256: String?

    public init(
        familyID: Data,
        messageID: String,
        timestampMs: UInt64,
        senderFingerprint: String,
        senderNickname: String,
        kind: FamilyArchiveKind,
        text: String,
        fileName: String? = nil,
        mimeType: String? = nil,
        fileBytes: Data? = nil,
        plainSHA256: String? = nil
    ) {
        self.familyID = familyID
        self.messageID = messageID
        self.timestampMs = timestampMs
        self.senderFingerprint = senderFingerprint
        self.senderNickname = senderNickname
        self.kind = kind
        self.text = text
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileBytes = fileBytes
        self.plainSHA256 = plainSHA256
    }

    public var fileHash: Data? {
        guard let fileBytes, !fileBytes.isEmpty else { return nil }
        return FamilyArchiveCrypto.sha256(fileBytes)
    }

    public var contentHash: Data {
        Self.contentHash(
            familyID: familyID,
            messageID: messageID,
            timestampMs: timestampMs,
            senderFingerprint: senderFingerprint,
            senderNickname: senderNickname,
            kind: kind,
            text: text
        )
    }

    var manifestEntry: FamilyArchiveManifestEntry {
        FamilyArchiveManifestEntry(
            messageID: messageID,
            contentHash: contentHash,
            fileHash: fileHash,
            timestampMs: timestampMs
        )
    }

    public static func contentHash(
        familyID: Data,
        messageID: String,
        timestampMs: UInt64,
        senderFingerprint: String,
        senderNickname: String,
        kind: FamilyArchiveKind,
        text: String
    ) -> Data {
        var data = Data("hearthside-family-archive-v1".utf8)
        appendLengthPrefixed(familyID, into: &data)
        appendLengthPrefixed(Data(messageID.utf8), into: &data)
        var stamp = timestampMs.bigEndian
        withUnsafeBytes(of: &stamp) { data.append(contentsOf: $0) }
        appendLengthPrefixed(Data(senderFingerprint.utf8), into: &data)
        appendLengthPrefixed(Data(senderNickname.utf8), into: &data)
        data.append(kind.rawValue)
        appendLengthPrefixed(Data(text.utf8), into: &data)
        return FamilyArchiveCrypto.sha256(data)
    }

    private static func appendLengthPrefixed(_ bytes: Data, into out: inout Data) {
        var len = UInt32(bytes.count).bigEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(bytes)
    }
}

public enum FamilyArchiveReconciler {
    /// Remote rows the local archive does not yet have. A matching message
    /// whose file hash is still missing counts as a gap. A different content
    /// hash is also a gap unless that exact remote hash was already rejected.
    static func gaps(
        local: [FamilyArchiveManifestEntry],
        remote: [FamilyArchiveManifestEntry],
        ignoredRemoteContentHashes: [String: Data] = [:]
    ) -> [FamilyArchiveManifestEntry] {
        let localByID = Dictionary(local.map { ($0.messageID, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var missing: [FamilyArchiveManifestEntry] = []
        for entry in remote {
            guard seen.insert(entry.messageID).inserted else { continue }
            guard let have = localByID[entry.messageID] else {
                missing.append(entry)
                continue
            }
            if have.contentHash != entry.contentHash {
                if ignoredRemoteContentHashes[entry.messageID] == entry.contentHash {
                    continue
                }
                missing.append(entry)
                continue
            }
            if entry.fileHash != nil && have.fileHash == nil {
                missing.append(entry)
            }
        }
        return missing
    }

    /// SHA-256 over the sorted manifest. Both sides compute this the same way,
    /// so a summary can say "we already match" without listing every ID.
    static func digest(of entries: [FamilyArchiveManifestEntry]) -> Data {
        var data = Data()
        for entry in entries.sorted(by: { $0.messageID < $1.messageID }) {
            appendLengthPrefixed(Data(entry.messageID.utf8), into: &data)
            data.append(entry.contentHash.prefix(32))
            if entry.contentHash.count < 32 {
                data.append(Data(repeating: 0, count: 32 - entry.contentHash.count))
            }
            if let fileHash = entry.fileHash {
                data.append(1)
                data.append(fileHash.prefix(32))
                if fileHash.count < 32 {
                    data.append(Data(repeating: 0, count: 32 - fileHash.count))
                }
            } else {
                data.append(0)
            }
            var stamp = entry.timestampMs.bigEndian
            withUnsafeBytes(of: &stamp) { data.append(contentsOf: $0) }
        }
        return FamilyArchiveCrypto.sha256(data)
    }

    private static func appendLengthPrefixed(_ bytes: Data, into out: inout Data) {
        var len = UInt32(bytes.count).bigEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(bytes)
    }
}
