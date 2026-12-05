//
// GroupArchiveIndexer.swift
// bitchat
//
// Incremental, low-priority indexing. Insight work never runs on the
// caller's thread. Panic wipe and Stealth Mode call `wipe`, which deletes
// the sealed SQLite file and its key.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Foundation
import HearthsideArchive

enum GroupArchiveIndexer {
    static func schedule(_ record: FamilyArchiveRecord) {
        let snapshot = record
        Task.detached(priority: .utility) {
            let document = ArchiveInsightExtractor.document(from: snapshot)
            GroupSQLiteSearchIndex.shared.upsert(document)
        }
    }

    static func search(_ query: ArchiveSearchQuery) -> [ArchiveSearchHit] {
        GroupSQLiteSearchIndex.shared.search(query)
    }

    static func seal() {
        GroupSQLiteSearchIndex.shared.seal()
    }

    static func wipe() {
        GroupSQLiteSearchIndex.shared.wipe()
    }
}
