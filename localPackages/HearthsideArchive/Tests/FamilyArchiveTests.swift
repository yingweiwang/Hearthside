//
// FamilyArchiveTests.swift
// bitchatTests
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Crypto
import Foundation
import Testing
@testable import HearthsideArchive

struct FamilyArchiveTests {
    private func familyID(_ byte: UInt8 = 0x11) -> Data {
        Data(repeating: byte, count: 16)
    }

    private func textRecord(
        family: Data,
        id: String,
        text: String,
        fingerprint: String = "aa",
        nickname: String = "Ada",
        timestampMs: UInt64 = 1_700_000_000_000,
        fileBytes: Data? = nil,
        mime: String? = nil
    ) -> FamilyArchiveRecord {
        FamilyArchiveRecord(
            familyID: family,
            messageID: id,
            timestampMs: timestampMs,
            senderFingerprint: fingerprint,
            senderNickname: nickname,
            kind: FamilyArchiveKind.infer(text: text, mimeType: mime, fileBytes: fileBytes),
            text: text,
            fileName: fileBytes == nil ? nil : "note.txt",
            mimeType: mime ?? (fileBytes == nil ? nil : "text/plain"),
            fileBytes: fileBytes
        )
    }

    private func memoryStore(budget: Int = 512 * 1024 * 1024) -> FamilyArchiveStore {
        FamilyArchiveStore(
            directory: nil,
            key: SymmetricKey(size: .bits256),
            mediaBudgetBytes: budget
        )
    }

    @Test func contentHashChangesWhenTextChanges() {
        let family = familyID()
        let left = textRecord(family: family, id: "m1", text: "hello")
        let right = textRecord(family: family, id: "m1", text: "hello!")
        #expect(left.contentHash == textRecord(family: family, id: "m1", text: "hello").contentHash)
        #expect(left.contentHash != right.contentHash)
        #expect(left.fileHash == nil)
    }

    @Test func reconcilerFindsMissingIDsAndMissingFilesButNotIdenticalRows() {
        let family = familyID()
        let local = textRecord(family: family, id: "a", text: "one", fileBytes: Data("file".utf8))
        let remoteSame = local
        let remoteMissingFile = textRecord(family: family, id: "a", text: "one", fileBytes: nil)
        let remoteNew = textRecord(family: family, id: "b", text: "two")
        let gaps = FamilyArchiveReconciler.gaps(
            local: [remoteMissingFile.manifestEntry],
            remote: [remoteSame.manifestEntry, remoteNew.manifestEntry]
        )
        #expect(gaps.map(\.messageID) == ["a", "b"])
        let conflict = textRecord(family: family, id: "a", text: "rewritten")
        let ignored = FamilyArchiveReconciler.gaps(
            local: [local.manifestEntry],
            remote: [conflict.manifestEntry],
            ignoredRemoteContentHashes: ["a": conflict.contentHash]
        )
        #expect(ignored.isEmpty)
    }

    @Test func markerRoundTripsAndRejectsTruncation() throws {
        let family = familyID()
        let record = textRecord(family: family, id: "m1", text: "dinner at 6")
        let frame = FamilyArchiveFrame.chunk(try #require(FamilyArchiveWire.chunks(for: record).first))
        let marker = try #require(FamilyArchiveWire.marker(for: frame))
        #expect(FamilyArchiveWire.isControlMarker(marker))
        #expect(FamilyArchiveWire.frame(from: marker) == frame)
        #expect(FamilyArchiveWire.frame(from: String(marker.dropLast(2))) == nil)
        #expect(marker.count <= FamilyArchiveWire.maxMarkerCharacters)
    }

    @Test func chunkedFileReassemblesAndRejectsABadHash() throws {
        let family = familyID()
        let payload = Data((0..<50_000).map { UInt8($0 % 251) })
        let record = textRecord(
            family: family,
            id: "photo",
            text: "pic",
            fileBytes: payload,
            mime: "image/jpeg"
        )
        let chunks = FamilyArchiveWire.chunks(for: record)
        #expect(chunks.count > 1)
        for chunk in chunks {
            let marker = try #require(FamilyArchiveWire.marker(for: .chunk(chunk)))
            #expect(marker.count <= FamilyArchiveWire.maxMarkerCharacters)
        }
        let rebuilt = try #require(FamilyArchiveWire.record(fromAssembled: chunks))
        #expect(rebuilt.fileBytes == payload)
        #expect(rebuilt.contentHash == record.contentHash)
        var tampered = chunks
        var first = tampered[0]
        first = FamilyArchiveChunk(
            familyID: first.familyID,
            messageID: first.messageID,
            contentHash: first.contentHash,
            fileHash: Data(repeating: 0xAB, count: 32),
            timestampMs: first.timestampMs,
            senderFingerprint: first.senderFingerprint,
            senderNickname: first.senderNickname,
            kind: first.kind,
            text: first.text,
            fileName: first.fileName,
            mimeType: first.mimeType,
            chunkIndex: first.chunkIndex,
            chunkCount: first.chunkCount,
            chunkBytes: first.chunkBytes
        )
        tampered[0] = first
        #expect(FamilyArchiveWire.record(fromAssembled: tampered) == nil)
    }

    @Test func sealedStoreRoundTripsAndWipeRemovesFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearthside-archive-\(UUID().uuidString)", isDirectory: true)
        let key = SymmetricKey(size: .bits256)
        let store = FamilyArchiveStore(directory: directory, key: key)
        let family = familyID()
        let record = textRecord(family: family, id: "m1", text: "keep me", fileBytes: Data("bytes".utf8))
        #expect(store.merge(record) == .inserted)
        #expect(store.merge(record) == .unchanged)
        let loaded = try #require(store.record(familyID: family, messageID: "m1"))
        #expect(loaded.text == "keep me")
        #expect(loaded.fileBytes == Data("bytes".utf8))
        let sealed = try Data(contentsOf: directory.appendingPathComponent("index.sealed"))
        #expect(!sealed.contains("keep me".data(using: .utf8)!))
        let reopened = FamilyArchiveStore(directory: directory, key: key)
        #expect(reopened.record(familyID: family, messageID: "m1")?.text == "keep me")
        let wrongKey = FamilyArchiveStore(directory: directory, key: SymmetricKey(size: .bits256))
        #expect(wrongKey.record(familyID: family, messageID: "m1") == nil)
        store.wipe()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func mergeFillsMissingBytesAndKeepsConflictingText() {
        let store = memoryStore()
        let family = familyID()
        let seeded = textRecord(family: family, id: "m", text: "same", fingerprint: "")
        #expect(store.merge(seeded) == .inserted)
        let withBytes = textRecord(
            family: family,
            id: "m",
            text: "same",
            fingerprint: "fp",
            fileBytes: Data("pdf".utf8),
            mime: "application/pdf"
        )
        #expect(store.merge(withBytes) == .updated)
        #expect(store.record(familyID: family, messageID: "m")?.fileBytes == Data("pdf".utf8))
        #expect(store.record(familyID: family, messageID: "m")?.senderFingerprint == "fp")
        let conflict = textRecord(family: family, id: "m", text: "different", fingerprint: "fp")
        #expect(store.merge(conflict) == .conflict)
        #expect(store.record(familyID: family, messageID: "m")?.text == "same")
        let gaps = FamilyArchiveReconciler.gaps(
            local: store.manifest(for: family),
            remote: [conflict.manifestEntry],
            ignoredRemoteContentHashes: store.ignoredHashes(for: family)
        )
        #expect(gaps.isEmpty)
    }

    @Test func mediaBudgetDropsOldestBytesAndKeepsTheMessage() {
        let store = memoryStore(budget: 8)
        let family = familyID()
        let older = textRecord(
            family: family,
            id: "old",
            text: "old",
            timestampMs: 1,
            fileBytes: Data(repeating: 1, count: 6),
            mime: "application/pdf"
        )
        let newer = textRecord(
            family: family,
            id: "new",
            text: "new",
            timestampMs: 2,
            fileBytes: Data(repeating: 2, count: 6),
            mime: "application/pdf"
        )
        #expect(store.merge(older) == .inserted)
        #expect(store.merge(newer) == .inserted)
        #expect(store.record(familyID: family, messageID: "old")?.fileBytes == nil)
        #expect(store.record(familyID: family, messageID: "old")?.text == "old")
        #expect(store.record(familyID: family, messageID: "new")?.fileBytes == Data(repeating: 2, count: 6))
    }

    @Test func twoArchivesConvergeIncludingAFileTheOtherHasNotSeen() throws {
        let family = familyID(0x22)
        let leftStore = memoryStore()
        let rightStore = memoryStore()
        let left = FamilyArchiveEngine(store: leftStore)
        let right = FamilyArchiveEngine(store: rightStore)
        let shared = textRecord(family: family, id: "shared", text: "we both have this", timestampMs: 10)
        #expect(leftStore.merge(shared) == .inserted)
        #expect(rightStore.merge(shared) == .inserted)
        let onlyLeft = textRecord(family: family, id: "left-only", text: "from ada", timestampMs: 20)
        let file = Data("family-doc".utf8)
        let onlyRight = textRecord(
            family: family,
            id: "right-file",
            text: "scan",
            timestampMs: 30,
            fileBytes: file,
            mime: "application/pdf"
        )
        #expect(leftStore.merge(onlyLeft) == .inserted)
        #expect(rightStore.merge(onlyRight) == .inserted)

        var toRight = [try #require(left.summaryFrame(for: family))]
        var toLeft = [try #require(right.summaryFrame(for: family))]
        for _ in 0..<40 {
            if toRight.isEmpty && toLeft.isEmpty { break }
            var nextLeft: [FamilyArchiveFrame] = []
            var nextRight: [FamilyArchiveFrame] = []
            for frame in toRight {
                let result = right.handle(frame, expectedFamilyID: family)
                nextLeft.append(contentsOf: result.replies)
            }
            for frame in toLeft {
                let result = left.handle(frame, expectedFamilyID: family)
                nextRight.append(contentsOf: result.replies)
            }
            toRight = nextRight
            toLeft = nextLeft
        }
        #expect(toRight.isEmpty && toLeft.isEmpty)
        #expect(rightStore.record(familyID: family, messageID: "left-only")?.text == "from ada")
        #expect(leftStore.record(familyID: family, messageID: "right-file")?.fileBytes == file)
        let leftDigest = FamilyArchiveReconciler.digest(of: leftStore.manifest(for: family))
        let rightDigest = FamilyArchiveReconciler.digest(of: rightStore.manifest(for: family))
        #expect(leftDigest == rightDigest)
    }

}
