//
// FamilyArchiveStore.swift
// bitchat
//
// Each record is sealed with ChaCha20-Poly1305 under a key that lives in the
// Keychain. The directory is nil for an in-memory store (tests, and Stealth
// Mode, which must not leave family history on disk). Panic wipe deletes the
// directory and the key.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Crypto
import Foundation

public enum FamilyArchiveMerge: Equatable, Sendable {
    case inserted
    case updated
    case unchanged
    case conflict
    case rejected
}

public final class FamilyArchiveStore: @unchecked Sendable {
    /// Oldest photo and document bytes are dropped first when the archive
    /// crosses this budget. The chat text and media marker stay, so a peer
    /// who still has the file can fill the bytes back in.
    public static let defaultMediaBudgetBytes = 512 * 1024 * 1024
    public static let maxFileBytes = 2 * 1024 * 1024

    private struct IndexItem: Codable {
        var entry: FamilyArchiveManifestEntry
        var fileName: String
        var plainSHA256: String?
        var mediaBytes: Int
    }

    private struct DiskIndex: Codable {
        var items: [String: IndexItem]
        var ignoredRemoteContentHashes: [String: Data]
    }

    private let lock = NSLock()
    private let directory: URL?
    private let key: SymmetricKey
    private let mediaBudgetBytes: Int
    private var items: [String: IndexItem] = [:]
    private var ignoredRemoteContentHashes: [String: Data] = [:]
    private var memoryRecords: [String: FamilyArchiveRecord] = [:]
    private var generation: UInt64 = 0
    private var mediaBytesUsed = 0

    public var storesOnDisk: Bool { directory != nil }

    public init(directory: URL?, key: SymmetricKey, mediaBudgetBytes: Int = FamilyArchiveStore.defaultMediaBudgetBytes) {
        self.directory = directory
        self.key = key
        self.mediaBudgetBytes = max(1, mediaBudgetBytes)
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.excludeFromBackup(directory)
            loadIndex()
        }
    }

    public func manifest(for familyID: Data) -> [FamilyArchiveManifestEntry] {
        lock.lock()
        defer { lock.unlock() }
        let prefix = Self.familyPrefix(familyID)
        return items.compactMap { key, item in
            key.hasPrefix(prefix) ? item.entry : nil
        }
    }

    public func ignoredHashes(for familyID: Data) -> [String: Data] {
        lock.lock()
        defer { lock.unlock() }
        let prefix = Self.familyPrefix(familyID)
        var result: [String: Data] = [:]
        for (key, hash) in ignoredRemoteContentHashes where key.hasPrefix(prefix) {
            result[String(key.dropFirst(prefix.count))] = hash
        }
        return result
    }

    public func record(familyID: Data, messageID: String) -> FamilyArchiveRecord? {
        lock.lock()
        defer { lock.unlock() }
        return loadRecordUnlocked(key: Self.storageKey(familyID: familyID, messageID: messageID))
    }

    public func record(matchingPlainSHA256 hex: String) -> FamilyArchiveRecord? {
        let normalized = hex.lowercased()
        lock.lock()
        defer { lock.unlock() }
        guard let match = items.first(where: { $0.value.plainSHA256 == normalized }) else { return nil }
        return loadRecordUnlocked(key: match.key)
    }

    @discardableResult
    public func merge(_ incoming: FamilyArchiveRecord) -> FamilyArchiveMerge {
        guard incoming.familyID.count == 16, !incoming.messageID.isEmpty else { return .rejected }
        if incoming.fileBytes?.count ?? 0 > Self.maxFileBytes { return .rejected }
        lock.lock()
        defer { lock.unlock() }
        let key = Self.storageKey(familyID: incoming.familyID, messageID: incoming.messageID)
        guard var existing = loadRecordUnlocked(key: key) else {
            guard saveUnlocked(incoming, key: key) else { return .rejected }
            enforceBudgetUnlocked()
            return .inserted
        }
        if existing.contentHash == incoming.contentHash && existing.fileHash == incoming.fileHash {
            return .unchanged
        }
        if existing.text != incoming.text {
            ignoredRemoteContentHashes[key] = incoming.contentHash
            persistIndexUnlocked()
            return .conflict
        }
        var changed = false
        if (existing.fileBytes == nil || existing.fileBytes?.isEmpty == true),
           let bytes = incoming.fileBytes, !bytes.isEmpty {
            existing.fileBytes = bytes
            existing.fileName = incoming.fileName ?? existing.fileName
            existing.mimeType = incoming.mimeType ?? existing.mimeType
            existing.kind = incoming.kind
            changed = true
        }
        if existing.senderFingerprint.isEmpty, !incoming.senderFingerprint.isEmpty {
            existing.senderFingerprint = incoming.senderFingerprint
            changed = true
        }
        if existing.senderNickname.isEmpty, !incoming.senderNickname.isEmpty {
            existing.senderNickname = incoming.senderNickname
            changed = true
        }
        guard changed else {
            if existing.contentHash != incoming.contentHash {
                ignoredRemoteContentHashes[key] = incoming.contentHash
                persistIndexUnlocked()
            }
            return .unchanged
        }
        guard saveUnlocked(existing, key: key) else { return .rejected }
        ignoredRemoteContentHashes.removeValue(forKey: key)
        enforceBudgetUnlocked()
        return .updated
    }

    func noteIgnoredRemoteHash(familyID: Data, messageID: String, contentHash: Data) {
        lock.lock()
        defer { lock.unlock() }
        ignoredRemoteContentHashes[Self.storageKey(familyID: familyID, messageID: messageID)] = contentHash
        persistIndexUnlocked()
    }

    /// Deletes sealed files. The caller deletes the Keychain key.
    public func wipe() {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        items.removeAll()
        ignoredRemoteContentHashes.removeAll()
        memoryRecords.removeAll()
        mediaBytesUsed = 0
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    func isOverMediaBudget() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return mediaBytesUsed > mediaBudgetBytes
    }

    // MARK: Persistence

    private func loadIndex() {
        guard let url = indexURL, let sealed = try? Data(contentsOf: url) else { return }
        guard let index: DiskIndex = unseal(sealed) else { return }
        items = index.items
        ignoredRemoteContentHashes = index.ignoredRemoteContentHashes
        mediaBytesUsed = items.values.reduce(0) { $0 + $1.mediaBytes }
    }

    private func saveUnlocked(_ record: FamilyArchiveRecord, key: String) -> Bool {
        let gen = generation
        let plainHash = record.plainSHA256?.lowercased()
        let mediaBytes = record.fileBytes?.count ?? 0
        if directory == nil {
            memoryRecords[key] = record
            items[key] = IndexItem(
                entry: record.manifestEntry,
                fileName: "",
                plainSHA256: plainHash,
                mediaBytes: mediaBytes
            )
            recountMediaUnlocked()
            return true
        }
        guard let fileURL = recordURL(fileName: Self.fileName(for: record.messageID)),
              let payload = try? JSONEncoder().encode(record),
              let sealed = seal(payload) else { return false }
        do {
            try sealed.write(to: fileURL, options: writingOptions)
            Self.excludeFromBackup(fileURL)
        } catch {
            return false
        }
        guard generation == gen else {
            try? FileManager.default.removeItem(at: fileURL)
            return false
        }
        items[key] = IndexItem(
            entry: record.manifestEntry,
            fileName: fileURL.lastPathComponent,
            plainSHA256: plainHash,
            mediaBytes: mediaBytes
        )
        recountMediaUnlocked()
        persistIndexUnlocked()
        return generation == gen
    }

    private func loadRecordUnlocked(key: String) -> FamilyArchiveRecord? {
        if directory == nil { return memoryRecords[key] }
        guard let item = items[key], let url = recordURL(fileName: item.fileName),
              let sealed = try? Data(contentsOf: url),
              let record: FamilyArchiveRecord = unseal(sealed) else { return nil }
        return record
    }

    private func enforceBudgetUnlocked() {
        guard mediaBytesUsed > mediaBudgetBytes else { return }
        let ranked = items
            .filter { $0.value.mediaBytes > 0 }
            .sorted { $0.value.entry.timestampMs < $1.value.entry.timestampMs }
        for (key, _) in ranked {
            guard mediaBytesUsed > mediaBudgetBytes else { break }
            guard var record = loadRecordUnlocked(key: key) else { continue }
            record.fileBytes = nil
            _ = saveUnlocked(record, key: key)
        }
    }

    private func recountMediaUnlocked() {
        mediaBytesUsed = items.values.reduce(0) { $0 + $1.mediaBytes }
    }

    private func persistIndexUnlocked() {
        guard let url = indexURL,
              let payload = try? JSONEncoder().encode(
                DiskIndex(items: items, ignoredRemoteContentHashes: ignoredRemoteContentHashes)
              ),
              let sealed = seal(payload) else { return }
        try? sealed.write(to: url, options: writingOptions)
        Self.excludeFromBackup(url)
    }

    private func seal<T: Encodable>(_ value: T) -> Data? {
        guard let payload = try? JSONEncoder().encode(value) else { return nil }
        return seal(payload)
    }

    private func seal(_ payload: Data) -> Data? {
        guard let sealed = try? ChaChaPoly.seal(payload, using: key) else { return nil }
        return sealed.combined
    }

    private func unseal<T: Decodable>(_ combined: Data) -> T? {
        guard let box = try? ChaChaPoly.SealedBox(combined: combined),
              let payload = try? ChaChaPoly.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: payload)
    }

    private var writingOptions: Data.WritingOptions {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        return options
    }

    private var indexURL: URL? {
        directory?.appendingPathComponent("index.sealed")
    }

    private func recordURL(fileName: String) -> URL? {
        guard let directory else { return nil }
        let folder = directory.appendingPathComponent("records", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(fileName)
    }

    private static func fileName(for messageID: String) -> String {
        FamilyArchiveCrypto.sha256(Data(messageID.utf8)).map { String(format: "%02x", $0) }.joined() + ".sealed"
    }

    private static func familyPrefix(_ familyID: Data) -> String {
        hex(familyID) + "|"
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    private static func storageKey(familyID: Data, messageID: String) -> String {
        familyPrefix(familyID) + messageID
    }
}
