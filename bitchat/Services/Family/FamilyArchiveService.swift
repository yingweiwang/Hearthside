//
// FamilyArchiveService.swift
// bitchat
//
// Process-wide archive. Everyday Mode seals it under a Keychain key. Stealth
// Mode and tests keep it in memory. Panic wipe and "clear history" delete the
// files and the key.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import CryptoKit
import Foundation
import HearthsideArchive
import Security

final class FamilyArchiveService: @unchecked Sendable {
    static let shared: FamilyArchiveService = FamilyArchiveService()

    private let lock = NSLock()
    private var store: FamilyArchiveStore
    private var engine: FamilyArchiveEngine
    private var keychain: KeychainManagerProtocol
    private let ephemeral: Bool

    private static let keyAccount = "hearthside.familyArchiveEncryptionKey"

    private init() {
        let ephemeral = TestEnvironment.isRunningTests
        self.ephemeral = ephemeral
        let keychain = KeychainManager.makeDefault()
        self.keychain = keychain
        let store = Self.makeStore(ephemeral: ephemeral, keychain: keychain)
        self.store = store
        self.engine = FamilyArchiveEngine(store: store)
    }

    /// Test and preview hook. Production uses `shared`.
    init(store: FamilyArchiveStore, keychain: KeychainManagerProtocol = KeychainManager.makeDefault(), ephemeral: Bool = true) {
        self.ephemeral = ephemeral
        self.keychain = keychain
        self.store = store
        self.engine = FamilyArchiveEngine(store: store)
    }

    @discardableResult
    func ingest(
        familyID: Data,
        messageID: String,
        timestamp: Date,
        senderFingerprint: String,
        senderNickname: String,
        text: String,
        fileBytes: Data? = nil,
        fileName: String? = nil,
        mimeType: String? = nil
    ) -> FamilyArchiveMerge {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !messageID.isEmpty, !trimmed.isEmpty, !FamilyArchiveWire.isControlMarker(trimmed) else {
            return .rejected
        }
        conformToPersistencePolicy()
        let descriptor = EncryptedRemoteMedia.parseMarker(from: trimmed)
        var bytes = fileBytes
        if bytes == nil, let descriptor,
           let url = BlossomMediaService.cachedDecryptedFileURL(for: descriptor),
           let cached = try? Data(contentsOf: url), !cached.isEmpty {
            bytes = cached
        }
        var kind = FamilyArchiveKind.infer(text: trimmed, mimeType: mimeType ?? descriptor?.m, fileBytes: bytes)
        if let descriptor {
            if descriptor.isImage { kind = .photo }
            else if descriptor.isAudio { kind = .other }
            else { kind = .document }
        }
        let record = FamilyArchiveRecord(
            familyID: familyID,
            messageID: messageID,
            timestampMs: UInt64(max(0, timestamp.timeIntervalSince1970 * 1000)),
            senderFingerprint: senderFingerprint,
            senderNickname: senderNickname,
            kind: kind,
            text: trimmed,
            fileName: fileName ?? descriptor?.n,
            mimeType: mimeType ?? descriptor?.m,
            fileBytes: bytes,
            plainSHA256: descriptor?.p.lowercased()
        )
        lock.lock()
        let merge = store.merge(record)
        lock.unlock()
        if merge == .inserted || merge == .updated {
            GroupArchiveIndexer.schedule(record)
        }
        return merge
    }

    func seedGroupMessages(
        familyID: Data,
        messages: [(id: String, timestamp: Date, sender: String, text: String)]
    ) {
        for message in messages {
            _ = ingest(
                familyID: familyID,
                messageID: message.id,
                timestamp: message.timestamp,
                senderFingerprint: "",
                senderNickname: message.sender,
                text: message.text
            )
        }
    }

    func summaryFrame(for familyID: Data) -> FamilyArchiveFrame? {
        conformToPersistencePolicy()
        lock.lock()
        defer { lock.unlock() }
        return engine.summaryFrame(for: familyID)
    }

    func handle(_ frame: FamilyArchiveFrame, expectedFamilyID: Data) -> FamilyArchiveHandleResult {
        conformToPersistencePolicy()
        lock.lock()
        defer { lock.unlock() }
        return engine.handle(frame, expectedFamilyID: expectedFamilyID)
    }

    /// Fills file bytes on a record whose chat text is the media marker for
    /// this plaintext hash. Called when Blossom (or a peer) has just produced
    /// the decrypted file.
    func attachPlaintext(_ plaintext: Data, plainSHA256 hex: String) {
        guard !plaintext.isEmpty, !hex.isEmpty else { return }
        conformToPersistencePolicy()
        lock.lock()
        defer { lock.unlock() }
        guard let existing = store.record(matchingPlainSHA256: hex),
              existing.fileBytes == nil else { return }
        var copy = existing
        copy.fileBytes = plaintext
        if copy.mimeType == nil {
            copy.mimeType = EncryptedRemoteMedia.parseMarker(from: existing.text)?.m
        }
        if copy.fileName == nil {
            copy.fileName = EncryptedRemoteMedia.parseMarker(from: existing.text)?.n
        }
        copy.kind = FamilyArchiveKind.infer(text: copy.text, mimeType: copy.mimeType, fileBytes: plaintext)
        _ = store.merge(copy)
    }

    func precacheIfArchived(_ descriptor: EncryptedRemoteMediaDescriptor) -> Bool {
        lock.lock()
        let record = store.record(matchingPlainSHA256: descriptor.p)
        lock.unlock()
        guard let bytes = record?.fileBytes, !bytes.isEmpty else { return false }
        return BlossomMediaService.precacheDecryptedFile(
            plaintext: bytes,
            descriptor: descriptor
        ) != nil || !PrivacyModeSettings.shouldPersistPrivateHistory()
    }

    func wipe() {
        GroupArchiveIndexer.wipe()
        lock.lock()
        store.wipe()
        lock.unlock()
        if !ephemeral {
            _ = keychain.deleteIdentityKey(forKey: Self.keyAccount)
            Self.removeArchiveDirectory()
        }
        lock.lock()
        let replacement = Self.makeStore(
            ephemeral: ephemeral || !PrivacyModeSettings.shouldPersistPrivateHistory(),
            keychain: keychain
        )
        store = replacement
        engine = FamilyArchiveEngine(store: replacement)
        lock.unlock()
    }

    // MARK: Private

    private func conformToPersistencePolicy() {
        let wantDisk = !ephemeral && PrivacyModeSettings.shouldPersistPrivateHistory()
        lock.lock()
        let hasDisk = store.storesOnDisk
        lock.unlock()
        guard wantDisk != hasDisk else { return }
        lock.lock()
        if !wantDisk {
            store.wipe()
            Self.removeArchiveDirectory()
            _ = keychain.deleteIdentityKey(forKey: Self.keyAccount)
        }
        let replacement = Self.makeStore(ephemeral: !wantDisk, keychain: keychain)
        store = replacement
        engine = FamilyArchiveEngine(store: replacement)
        lock.unlock()
    }

    private static func makeStore(ephemeral: Bool, keychain: KeychainManagerProtocol) -> FamilyArchiveStore {
        if ephemeral {
            return FamilyArchiveStore(directory: nil, key: SymmetricKey(size: .bits256))
        }
        let key = loadOrCreateKey(keychain: keychain)
        let directory = archiveDirectory()
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return FamilyArchiveStore(directory: directory, key: key)
    }

    private static func loadOrCreateKey(keychain: KeychainManagerProtocol) -> SymmetricKey {
        if let existing = keychain.getIdentityKey(forKey: keyAccount), existing.count == 32 {
            return SymmetricKey(data: existing)
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = status == errSecSuccess ? Data(bytes) : Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        _ = keychain.saveIdentityKey(data, forKey: keyAccount)
        return SymmetricKey(data: data)
    }

    private static func archiveDirectory() -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        return base.appendingPathComponent("hearthside-family-archive", isDirectory: true)
    }

    private static func removeArchiveDirectory() {
        guard let directory = archiveDirectory() else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}
