//
// FamilyArchiveWire.swift
// bitchat
//
// Compact frames carried inside a group message as
// `[hearthside-archive:v1:<base64url>]`. Group messages are already sealed
// with the family epoch key, so relays only see that ciphertext. Frames stay
// under the composer limit; large files are sliced.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Foundation

public enum FamilyArchiveFrame: Equatable, Sendable {
    case summary(familyID: Data, total: UInt32, digest: Data, recent: [FamilyArchiveManifestEntry])
    case pageRequest(familyID: Data, page: UInt16)
    case pages(familyID: Data, pageStart: UInt16, pageCount: UInt16, entries: [FamilyArchiveManifestEntry])
    case request(familyID: Data, messageIDs: [String])
    case chunk(FamilyArchiveChunk)

    var familyID: Data {
        switch self {
        case .summary(let familyID, _, _, _),
             .pageRequest(let familyID, _),
             .pages(let familyID, _, _, _),
             .request(let familyID, _):
            return familyID
        case .chunk(let chunk):
            return chunk.familyID
        }
    }
}

public struct FamilyArchiveChunk: Equatable, Sendable {
    let familyID: Data
    let messageID: String
    let contentHash: Data
    let fileHash: Data?
    let timestampMs: UInt64
    let senderFingerprint: String
    let senderNickname: String
    let kind: FamilyArchiveKind
    /// Chat text. Empty when a long text message is carried in `chunkBytes`.
    let text: String
    let fileName: String?
    let mimeType: String?
    let chunkIndex: UInt16
    let chunkCount: UInt16
    let chunkBytes: Data
}

public enum FamilyArchiveWire {
    static let markerPrefix = "[hearthside-archive:v1:"
    static let markerSuffix = "]"
    static let magic = Data("HSAR1".utf8)
    static let version: UInt8 = 1
    static let pageSize = 40
    static let maxPagesPerBatch = 4
    static let maxRecentEntries = 40
    static let maxIDsPerRequest = 8
    static let maxChunkBytes = 24 * 1024
    /// Leave room under `TransportConfig.maxMessageLength` (60_000) after base64.
    static let maxMarkerCharacters = 48_000
    static let maxMessageIDLength = 80
    static let maxShortStringLength = 120
    static let maxTextFieldLength = 4_000

    private enum FrameType: UInt8 {
        case summary = 1
        case pages = 2
        case request = 3
        case chunk = 4
        case pageRequest = 5
    }

    public static func isControlMarker(_ content: String) -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix(markerPrefix) && trimmed.hasSuffix(markerSuffix)
    }

    public static func marker(for frame: FamilyArchiveFrame) -> String? {
        guard let encoded = encode(frame) else { return nil }
        let marker = markerPrefix + FamilyArchiveBase64URL.encode(encoded) + markerSuffix
        guard marker.count <= maxMarkerCharacters else { return nil }
        return marker
    }

    public static func frame(from content: String) -> FamilyArchiveFrame? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(markerPrefix), trimmed.hasSuffix(markerSuffix) else { return nil }
        let payload = String(trimmed.dropFirst(markerPrefix.count).dropLast(markerSuffix.count))
        guard let data = FamilyArchiveBase64URL.decode(payload) else { return nil }
        return decode(data)
    }

    public static func chunks(for record: FamilyArchiveRecord) -> [FamilyArchiveChunk] {
        let longText = record.kind == .text && record.text.utf8.count > maxTextFieldLength
        let textField = longText ? "" : record.text
        let payload: Data
        if longText {
            payload = Data(record.text.utf8)
        } else {
            payload = record.fileBytes ?? Data()
        }
        let fileHash = longText ? nil : record.fileHash
        if payload.isEmpty {
            return [
                FamilyArchiveChunk(
                    familyID: record.familyID,
                    messageID: record.messageID,
                    contentHash: record.contentHash,
                    fileHash: nil,
                    timestampMs: record.timestampMs,
                    senderFingerprint: record.senderFingerprint,
                    senderNickname: record.senderNickname,
                    kind: record.kind,
                    text: textField,
                    fileName: record.fileName,
                    mimeType: record.mimeType,
                    chunkIndex: 0,
                    chunkCount: 1,
                    chunkBytes: Data()
                )
            ]
        }
        let count = (payload.count + maxChunkBytes - 1) / maxChunkBytes
        guard count > 0, count <= Int(UInt16.max) else { return [] }
        var chunks: [FamilyArchiveChunk] = []
        chunks.reserveCapacity(count)
        var offset = 0
        var index = 0
        while offset < payload.count {
            let end = min(offset + maxChunkBytes, payload.count)
            chunks.append(
                FamilyArchiveChunk(
                    familyID: record.familyID,
                    messageID: record.messageID,
                    contentHash: record.contentHash,
                    fileHash: fileHash,
                    timestampMs: record.timestampMs,
                    senderFingerprint: record.senderFingerprint,
                    senderNickname: record.senderNickname,
                    kind: record.kind,
                    text: textField,
                    fileName: record.fileName,
                    mimeType: record.mimeType,
                    chunkIndex: UInt16(index),
                    chunkCount: UInt16(count),
                    chunkBytes: payload.subdata(in: offset..<end)
                )
            )
            offset = end
            index += 1
        }
        return chunks
    }

    public static func record(fromAssembled chunks: [FamilyArchiveChunk]) -> FamilyArchiveRecord? {
        guard let first = chunks.first,
              first.chunkCount > 0,
              chunks.count == Int(first.chunkCount),
              Set(chunks.map(\.chunkIndex)).count == chunks.count else {
            return nil
        }
        let ordered = chunks.sorted { $0.chunkIndex < $1.chunkIndex }
        guard ordered.indices.allSatisfy({ ordered[$0].chunkIndex == UInt16($0) }) else { return nil }
        guard ordered.allSatisfy({
            $0.messageID == first.messageID
                && $0.familyID == first.familyID
                && $0.contentHash == first.contentHash
                && $0.fileHash == first.fileHash
                && $0.kind == first.kind
                && $0.text == first.text
                && $0.chunkCount == first.chunkCount
        }) else { return nil }
        var payload = Data()
        for chunk in ordered {
            guard chunk.chunkBytes.count <= maxChunkBytes else { return nil }
            payload.append(chunk.chunkBytes)
        }
        let text: String
        let fileBytes: Data?
        if first.kind == .text && first.text.isEmpty {
            guard first.fileHash == nil, let decoded = String(data: payload, encoding: .utf8) else { return nil }
            text = decoded
            fileBytes = nil
        } else {
            text = first.text
            if let fileHash = first.fileHash {
                guard !payload.isEmpty, FamilyArchiveCrypto.sha256(payload) == fileHash else { return nil }
                fileBytes = payload
            } else {
                guard payload.isEmpty else { return nil }
                fileBytes = nil
            }
        }
        let record = FamilyArchiveRecord(
            familyID: first.familyID,
            messageID: first.messageID,
            timestampMs: first.timestampMs,
            senderFingerprint: first.senderFingerprint,
            senderNickname: first.senderNickname,
            kind: first.kind,
            text: text,
            fileName: first.fileName,
            mimeType: first.mimeType,
            fileBytes: fileBytes
        )
        guard record.contentHash == first.contentHash else { return nil }
        return record
    }

    // MARK: Binary

    static func encode(_ frame: FamilyArchiveFrame) -> Data? {
        var out = magic
        out.append(version)
        switch frame {
        case .summary(let familyID, let total, let digest, let recent):
            guard familyID.count == 16, digest.count == 32, recent.count <= maxRecentEntries else { return nil }
            out.append(FrameType.summary.rawValue)
            out.append(familyID)
            appendU32(total, into: &out)
            out.append(digest)
            guard appendEntries(recent, into: &out) else { return nil }
        case .pageRequest(let familyID, let page):
            guard familyID.count == 16 else { return nil }
            out.append(FrameType.pageRequest.rawValue)
            out.append(familyID)
            appendU16(page, into: &out)
        case .pages(let familyID, let pageStart, let pageCount, let entries):
            guard familyID.count == 16, entries.count <= pageSize * maxPagesPerBatch else { return nil }
            out.append(FrameType.pages.rawValue)
            out.append(familyID)
            appendU16(pageStart, into: &out)
            appendU16(pageCount, into: &out)
            guard appendEntries(entries, into: &out) else { return nil }
        case .request(let familyID, let messageIDs):
            guard familyID.count == 16, messageIDs.count <= maxIDsPerRequest else { return nil }
            out.append(FrameType.request.rawValue)
            out.append(familyID)
            guard appendIDs(messageIDs, into: &out) else { return nil }
        case .chunk(let chunk):
            guard appendChunk(chunk, into: &out) else { return nil }
        }
        return out
    }

    static func decode(_ data: Data) -> FamilyArchiveFrame? {
        var reader = Reader(data)
        guard reader.take(magic.count) == magic, reader.u8() == version else { return nil }
        guard let typeRaw = reader.u8(), let type = FrameType(rawValue: typeRaw) else { return nil }
        switch type {
        case .summary:
            guard let familyID = reader.fixed(16),
                  let total = reader.u32(),
                  let digest = reader.fixed(32),
                  let recent = reader.entries(),
                  recent.count <= maxRecentEntries,
                  reader.isAtEnd else { return nil }
            return .summary(familyID: familyID, total: total, digest: digest, recent: recent)
        case .pageRequest:
            guard let familyID = reader.fixed(16),
                  let page = reader.u16(),
                  reader.isAtEnd else { return nil }
            return .pageRequest(familyID: familyID, page: page)
        case .pages:
            guard let familyID = reader.fixed(16),
                  let pageStart = reader.u16(),
                  let pageCount = reader.u16(),
                  let entries = reader.entries(),
                  entries.count <= pageSize * maxPagesPerBatch,
                  reader.isAtEnd else { return nil }
            return .pages(familyID: familyID, pageStart: pageStart, pageCount: pageCount, entries: entries)
        case .request:
            guard let familyID = reader.fixed(16),
                  let ids = reader.ids(),
                  ids.count <= maxIDsPerRequest,
                  reader.isAtEnd else { return nil }
            return .request(familyID: familyID, messageIDs: ids)
        case .chunk:
            guard let chunk = reader.chunk(), reader.isAtEnd else { return nil }
            return .chunk(chunk)
        }
    }

    private static func appendEntries(_ entries: [FamilyArchiveManifestEntry], into out: inout Data) -> Bool {
        guard entries.count <= Int(UInt16.max) else { return false }
        appendU16(UInt16(entries.count), into: &out)
        for entry in entries {
            guard appendShort(entry.messageID, max: maxMessageIDLength, into: &out),
                  entry.contentHash.count == 32 else { return false }
            out.append(entry.contentHash)
            if let fileHash = entry.fileHash {
                guard fileHash.count == 32 else { return false }
                out.append(1)
                out.append(fileHash)
            } else {
                out.append(0)
            }
            appendU64(entry.timestampMs, into: &out)
        }
        return true
    }

    private static func appendIDs(_ ids: [String], into out: inout Data) -> Bool {
        guard ids.count <= Int(UInt16.max) else { return false }
        appendU16(UInt16(ids.count), into: &out)
        for id in ids {
            guard appendShort(id, max: maxMessageIDLength, into: &out) else { return false }
        }
        return true
    }

    private static func appendChunk(_ chunk: FamilyArchiveChunk, into out: inout Data) -> Bool {
        guard chunk.familyID.count == 16,
              chunk.contentHash.count == 32,
              chunk.chunkBytes.count <= maxChunkBytes,
              chunk.text.utf8.count <= maxTextFieldLength,
              chunk.chunkCount > 0,
              chunk.chunkIndex < chunk.chunkCount else { return false }
        out.append(FrameType.chunk.rawValue)
        out.append(chunk.familyID)
        guard appendShort(chunk.messageID, max: maxMessageIDLength, into: &out) else { return false }
        out.append(chunk.contentHash)
        if let fileHash = chunk.fileHash {
            guard fileHash.count == 32 else { return false }
            out.append(1)
            out.append(fileHash)
        } else {
            out.append(0)
        }
        appendU64(chunk.timestampMs, into: &out)
        guard appendShort(chunk.senderFingerprint, max: maxShortStringLength, into: &out),
              appendShort(chunk.senderNickname, max: maxShortStringLength, into: &out) else { return false }
        out.append(chunk.kind.rawValue)
        guard appendCounted(Data(chunk.text.utf8), max: maxTextFieldLength, into: &out) else { return false }
        guard appendOptionalShort(chunk.fileName, max: maxShortStringLength, into: &out),
              appendOptionalShort(chunk.mimeType, max: maxShortStringLength, into: &out) else { return false }
        appendU16(chunk.chunkIndex, into: &out)
        appendU16(chunk.chunkCount, into: &out)
        appendU32(UInt32(chunk.chunkBytes.count), into: &out)
        out.append(chunk.chunkBytes)
        return true
    }

    private static func appendShort(_ value: String, max: Int, into out: inout Data) -> Bool {
        let bytes = Data(value.utf8)
        guard bytes.count <= max, bytes.count <= Int(UInt8.max) else { return false }
        out.append(UInt8(bytes.count))
        out.append(bytes)
        return true
    }

    private static func appendOptionalShort(_ value: String?, max: Int, into out: inout Data) -> Bool {
        guard let value else {
            out.append(0)
            return true
        }
        let bytes = Data(value.utf8)
        guard bytes.count <= max, bytes.count <= Int(UInt8.max) else { return false }
        out.append(1)
        out.append(UInt8(bytes.count))
        out.append(bytes)
        return true
    }

    private static func appendCounted(_ bytes: Data, max: Int, into out: inout Data) -> Bool {
        guard bytes.count <= max else { return false }
        appendU32(UInt32(bytes.count), into: &out)
        out.append(bytes)
        return true
    }

    private static func appendU16(_ value: UInt16, into out: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
    }

    private static func appendU32(_ value: UInt32, into out: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
    }

    private static func appendU64(_ value: UInt64, into out: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
    }

    private struct Reader {
        let data: Data
        var offset = 0

        init(_ data: Data) { self.data = data }

        var isAtEnd: Bool { offset == data.count }

        mutating func u8() -> UInt8? {
            guard offset < data.count else { return nil }
            let value = data[data.startIndex + offset]
            offset += 1
            return value
        }

        mutating func u16() -> UInt16? {
            guard let bytes = fixed(2) else { return nil }
            return UInt16(bytes[bytes.startIndex]) << 8 | UInt16(bytes[bytes.startIndex + 1])
        }

        mutating func u32() -> UInt32? {
            guard let bytes = fixed(4) else { return nil }
            var value: UInt32 = 0
            for byte in bytes { value = (value << 8) | UInt32(byte) }
            return value
        }

        mutating func u64() -> UInt64? {
            guard let bytes = fixed(8) else { return nil }
            var value: UInt64 = 0
            for byte in bytes { value = (value << 8) | UInt64(byte) }
            return value
        }

        mutating func fixed(_ count: Int) -> Data? {
            guard count >= 0, offset + count <= data.count else { return nil }
            let start = data.startIndex + offset
            let end = start + count
            offset += count
            return data.subdata(in: start..<end)
        }

        mutating func take(_ count: Int) -> Data? { fixed(count) }

        mutating func shortString(max: Int) -> String? {
            guard let length = u8(), Int(length) <= max, let bytes = fixed(Int(length)) else { return nil }
            return String(data: bytes, encoding: .utf8)
        }

        mutating func optionalShort(max: Int) -> String?? {
            guard let flag = u8() else { return nil }
            switch flag {
            case 0: return .some(nil)
            case 1: return shortString(max: max).map(Optional.some)
            default: return nil
            }
        }

        mutating func countedBytes(max: Int) -> Data? {
            guard let length = u32(), Int(length) <= max, let bytes = fixed(Int(length)) else { return nil }
            return bytes
        }

        mutating func entries() -> [FamilyArchiveManifestEntry]? {
            guard let count = u16() else { return nil }
            var entries: [FamilyArchiveManifestEntry] = []
            entries.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard let messageID = shortString(max: FamilyArchiveWire.maxMessageIDLength),
                      !messageID.isEmpty,
                      let contentHash = fixed(32),
                      let flag = u8() else { return nil }
                let fileHash: Data?
                switch flag {
                case 0: fileHash = nil
                case 1:
                    guard let hash = fixed(32) else { return nil }
                    fileHash = hash
                default: return nil
                }
                guard let timestamp = u64() else { return nil }
                entries.append(
                    FamilyArchiveManifestEntry(
                        messageID: messageID,
                        contentHash: contentHash,
                        fileHash: fileHash,
                        timestampMs: timestamp
                    )
                )
            }
            return entries
        }

        mutating func ids() -> [String]? {
            guard let count = u16() else { return nil }
            var ids: [String] = []
            ids.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard let id = shortString(max: FamilyArchiveWire.maxMessageIDLength), !id.isEmpty else { return nil }
                ids.append(id)
            }
            return ids
        }

        mutating func chunk() -> FamilyArchiveChunk? {
            guard let familyID = fixed(16),
                  let messageID = shortString(max: FamilyArchiveWire.maxMessageIDLength),
                  !messageID.isEmpty,
                  let contentHash = fixed(32),
                  let flag = u8() else { return nil }
            let fileHash: Data?
            switch flag {
            case 0: fileHash = nil
            case 1:
                guard let hash = fixed(32) else { return nil }
                fileHash = hash
            default: return nil
            }
            guard let timestamp = u64(),
                  let fingerprint = shortString(max: FamilyArchiveWire.maxShortStringLength),
                  let nickname = shortString(max: FamilyArchiveWire.maxShortStringLength),
                  let kindRaw = u8(),
                  let kind = FamilyArchiveKind(rawValue: kindRaw),
                  let textBytes = countedBytes(max: FamilyArchiveWire.maxTextFieldLength),
                  let text = String(data: textBytes, encoding: .utf8),
                  let fileName = optionalShort(max: FamilyArchiveWire.maxShortStringLength),
                  let mimeType = optionalShort(max: FamilyArchiveWire.maxShortStringLength),
                  let chunkIndex = u16(),
                  let chunkCount = u16(),
                  chunkCount > 0,
                  chunkIndex < chunkCount,
                  let chunkBytes = countedBytes(max: FamilyArchiveWire.maxChunkBytes) else { return nil }
            return FamilyArchiveChunk(
                familyID: familyID,
                messageID: messageID,
                contentHash: contentHash,
                fileHash: fileHash,
                timestampMs: timestamp,
                senderFingerprint: fingerprint,
                senderNickname: nickname,
                kind: kind,
                text: text,
                fileName: fileName,
                mimeType: mimeType,
                chunkIndex: chunkIndex,
                chunkCount: chunkCount,
                chunkBytes: chunkBytes
            )
        }
    }
}

enum FamilyArchiveBase64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        var padded = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = padded.count % 4
        if remainder != 0 {
            padded += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: padded)
    }
}
