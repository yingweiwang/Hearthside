//
// FamilyArchiveEngine.swift
// bitchat
//
// Turns two archives into the same set of messages. One side offers a digest.
// If it differs, the other side walks manifest pages, asks for the missing
// IDs, and applies chunked records. The exchange stops once the digests match
// or a conflicting text body has been remembered so it is not fetched forever.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Foundation

public struct FamilyArchiveHandleResult: Equatable, Sendable {
    public var replies: [FamilyArchiveFrame] = []
    /// Records that were not in the archive before this frame.
    public var inserted: [FamilyArchiveRecord] = []
    /// Records that gained file bytes or a sender fingerprint.
    public var updated: [FamilyArchiveRecord] = []

    public init(
        replies: [FamilyArchiveFrame] = [],
        inserted: [FamilyArchiveRecord] = [],
        updated: [FamilyArchiveRecord] = []
    ) {
        self.replies = replies
        self.inserted = inserted
        self.updated = updated
    }
}

public final class FamilyArchiveEngine {
    private let store: FamilyArchiveStore
    private var remoteDigest: [String: Data] = [:]
    private var remoteEntries: [String: [String: FamilyArchiveManifestEntry]] = [:]
    private var nextPage: [String: Int] = [:]
    private var knownPageCount: [String: Int] = [:]
    private var partialChunks: [String: [Int: FamilyArchiveChunk]] = [:]

    public init(store: FamilyArchiveStore) {
        self.store = store
    }

    public func summaryFrame(for familyID: Data) -> FamilyArchiveFrame? {
        let entries = store.manifest(for: familyID)
        let recent = entries
            .sorted { $0.timestampMs > $1.timestampMs }
            .prefix(FamilyArchiveWire.maxRecentEntries)
        let frame = FamilyArchiveFrame.summary(
            familyID: familyID,
            total: UInt32(min(entries.count, Int(UInt32.max))),
            digest: FamilyArchiveReconciler.digest(of: entries),
            recent: Array(recent)
        )
        return FamilyArchiveWire.marker(for: frame) == nil ? nil : frame
    }

    public func handle(_ frame: FamilyArchiveFrame, expectedFamilyID: Data) -> FamilyArchiveHandleResult {
        guard frame.familyID == expectedFamilyID else { return FamilyArchiveHandleResult() }
        switch frame {
        case .summary(_, let total, let digest, let recent):
            return handleSummary(familyID: expectedFamilyID, total: total, digest: digest, recent: recent)
        case .pageRequest(_, let page):
            return FamilyArchiveHandleResult(replies: pageFrames(familyID: expectedFamilyID, startingAt: Int(page)))
        case .pages(_, let pageStart, let pageCount, let entries):
            return handlePages(familyID: expectedFamilyID, pageStart: Int(pageStart), pageCount: Int(pageCount), entries: entries)
        case .request(_, let messageIDs):
            return FamilyArchiveHandleResult(replies: chunkFrames(familyID: expectedFamilyID, messageIDs: messageIDs))
        case .chunk(let chunk):
            return handleChunk(chunk, familyID: expectedFamilyID)
        }
    }

    // MARK: Summary and pages

    private func handleSummary(
        familyID: Data,
        total: UInt32,
        digest: Data,
        recent: [FamilyArchiveManifestEntry]
    ) -> FamilyArchiveHandleResult {
        let key = familyKey(familyID)
        let local = store.manifest(for: familyID)
        if FamilyArchiveReconciler.digest(of: local) == digest {
            remoteDigest[key] = digest
            remoteEntries[key] = Dictionary(uniqueKeysWithValues: local.map { ($0.messageID, $0) })
            nextPage[key] = nil
            return FamilyArchiveHandleResult()
        }
        if remoteDigest[key] != digest {
            remoteDigest[key] = digest
            remoteEntries[key] = [:]
            nextPage[key] = 0
            knownPageCount[key] = max(1, (Int(total) + FamilyArchiveWire.pageSize - 1) / FamilyArchiveWire.pageSize)
        }
        remember(recent, familyID: familyID)
        let known = Array((remoteEntries[key] ?? [:]).values)
        let gapSource = nextPage[key] == nil && known.count > recent.count ? known : recent
        var replies = requestFrames(for: gaps(in: gapSource, familyID: familyID), familyID: familyID)
        if let page = nextPage[key] {
            replies.append(.pageRequest(familyID: familyID, page: UInt16(page)))
        }
        return FamilyArchiveHandleResult(replies: replies)
    }

    private func handlePages(
        familyID: Data,
        pageStart: Int,
        pageCount: Int,
        entries: [FamilyArchiveManifestEntry]
    ) -> FamilyArchiveHandleResult {
        let key = familyKey(familyID)
        knownPageCount[key] = max(pageCount, 1)
        remember(entries, familyID: familyID)
        let pagesInBatch = max(1, (entries.count + FamilyArchiveWire.pageSize - 1) / FamilyArchiveWire.pageSize)
        let coveredThrough = pageStart + pagesInBatch
        if coveredThrough >= knownPageCount[key] ?? 0 {
            nextPage[key] = nil
        } else {
            nextPage[key] = coveredThrough
        }
        var replies = requestFrames(for: gaps(in: entries, familyID: familyID), familyID: familyID)
        if nextPage[key] != nil, replies.isEmpty, let page = nextPage[key] {
            replies.append(.pageRequest(familyID: familyID, page: UInt16(page)))
        } else if let page = nextPage[key], replies.count < 2 {
            replies.append(.pageRequest(familyID: familyID, page: UInt16(page)))
        }
        return FamilyArchiveHandleResult(replies: replies)
    }

    private func pageFrames(familyID: Data, startingAt page: Int) -> [FamilyArchiveFrame] {
        let entries = store.manifest(for: familyID).sorted { $0.messageID < $1.messageID }
        let pageCount = max(1, (entries.count + FamilyArchiveWire.pageSize - 1) / FamilyArchiveWire.pageSize)
        guard page >= 0, page < pageCount else {
            let frame = FamilyArchiveFrame.pages(
                familyID: familyID,
                pageStart: 0,
                pageCount: UInt16(pageCount),
                entries: []
            )
            return FamilyArchiveWire.marker(for: frame) == nil ? [] : [frame]
        }
        var included = 0
        var batch: [FamilyArchiveManifestEntry] = []
        var cursor = page
        while cursor < pageCount && included < FamilyArchiveWire.maxPagesPerBatch {
            let start = cursor * FamilyArchiveWire.pageSize
            let end = min(start + FamilyArchiveWire.pageSize, entries.count)
            if start < entries.count {
                batch.append(contentsOf: entries[start..<end])
            }
            cursor += 1
            included += 1
            if let frame = makePages(familyID: familyID, pageStart: page, pageCount: pageCount, entries: batch),
               FamilyArchiveWire.marker(for: frame) == nil {
                batch.removeLast(end - start)
                cursor -= 1
                break
            }
        }
        guard let frame = makePages(familyID: familyID, pageStart: page, pageCount: pageCount, entries: batch) else {
            return []
        }
        return [frame]
    }

    private func makePages(
        familyID: Data,
        pageStart: Int,
        pageCount: Int,
        entries: [FamilyArchiveManifestEntry]
    ) -> FamilyArchiveFrame? {
        guard pageStart <= Int(UInt16.max), pageCount <= Int(UInt16.max), pageCount > 0 else { return nil }
        return .pages(
            familyID: familyID,
            pageStart: UInt16(pageStart),
            pageCount: UInt16(pageCount),
            entries: entries
        )
    }

    // MARK: Records

    private func chunkFrames(familyID: Data, messageIDs: [String]) -> [FamilyArchiveFrame] {
        var frames: [FamilyArchiveFrame] = []
        for messageID in messageIDs.prefix(FamilyArchiveWire.maxIDsPerRequest) {
            guard let record = store.record(familyID: familyID, messageID: messageID) else { continue }
            let chunks = FamilyArchiveWire.chunks(for: record)
            guard frames.count + chunks.count <= 96 else { break }
            for chunk in chunks {
                guard let frame = Optional(FamilyArchiveFrame.chunk(chunk)),
                      FamilyArchiveWire.marker(for: frame) != nil else { continue }
                frames.append(frame)
            }
        }
        return frames
    }

    private func handleChunk(_ chunk: FamilyArchiveChunk, familyID: Data) -> FamilyArchiveHandleResult {
        guard chunk.chunkCount > 0, chunk.chunkIndex < chunk.chunkCount else { return FamilyArchiveHandleResult() }
        let key = familyKey(familyID) + "|" + chunk.messageID
        var parts = partialChunks[key] ?? [:]
        parts[Int(chunk.chunkIndex)] = chunk
        guard parts.count == Int(chunk.chunkCount) else {
            partialChunks[key] = parts
            return FamilyArchiveHandleResult()
        }
        partialChunks[key] = nil
        guard let record = FamilyArchiveWire.record(fromAssembled: Array(parts.values)) else {
            return FamilyArchiveHandleResult()
        }
        let merge = store.merge(record)
        if merge == .conflict {
            store.noteIgnoredRemoteHash(familyID: familyID, messageID: record.messageID, contentHash: record.contentHash)
        }
        var result = FamilyArchiveHandleResult()
        switch merge {
        case .inserted:
            result.inserted = [record]
        case .updated:
            if let stored = store.record(familyID: familyID, messageID: record.messageID) {
                result.updated = [stored]
            }
        case .unchanged, .conflict, .rejected:
            break
        }
        let pending = pendingGapIDs(familyID: familyID)
        result.replies = requestFrames(for: pending, familyID: familyID)
        if result.replies.isEmpty, let page = nextPage[familyKey(familyID)] {
            result.replies = [.pageRequest(familyID: familyID, page: UInt16(page))]
        }
        return result
    }

    // MARK: Gaps

    private func remember(_ entries: [FamilyArchiveManifestEntry], familyID: Data) {
        let key = familyKey(familyID)
        var known = remoteEntries[key] ?? [:]
        for entry in entries {
            known[entry.messageID] = entry
        }
        remoteEntries[key] = known
    }

    private func gaps(in entries: [FamilyArchiveManifestEntry], familyID: Data) -> [FamilyArchiveManifestEntry] {
        FamilyArchiveReconciler.gaps(
            local: store.manifest(for: familyID),
            remote: entries,
            ignoredRemoteContentHashes: store.ignoredHashes(for: familyID)
        )
    }

    private func pendingGapIDs(familyID: Data) -> [FamilyArchiveManifestEntry] {
        let known = Array((remoteEntries[familyKey(familyID)] ?? [:]).values)
        return gaps(in: known, familyID: familyID)
    }

    private func requestFrames(for entries: [FamilyArchiveManifestEntry], familyID: Data) -> [FamilyArchiveFrame] {
        let ids = entries.prefix(FamilyArchiveWire.maxIDsPerRequest).map(\.messageID)
        guard !ids.isEmpty else { return [] }
        return [.request(familyID: familyID, messageIDs: ids)]
    }

    private func familyKey(_ familyID: Data) -> String {
        familyID.map { String(format: "%02x", $0) }.joined()
    }
}
