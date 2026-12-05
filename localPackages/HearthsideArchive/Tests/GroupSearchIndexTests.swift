//
// GroupSearchIndexTests.swift
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Crypto
import Foundation
import Testing
@testable import HearthsideArchive

struct GroupSearchIndexTests {
    private func group(_ byte: UInt8) -> Data {
        Data(repeating: byte, count: 16)
    }

    private func document(
        group: Data,
        id: String,
        kind: ArchiveItemKind = .chat,
        sender: String = "Ada",
        when: UInt64 = 1_000,
        place: String = "",
        caption: String
    ) -> ArchiveSearchDocument {
        ArchiveSearchDocument(
            groupID: group,
            messageID: id,
            kind: kind,
            sender: sender,
            createdAtMs: when,
            place: place,
            caption: caption,
            tags: kind == .photo ? ["photo"] : [],
            embedding: ArchiveEmbeddings.embed(caption)
        )
    }

    @Test func groupsDoNotSeeEachOthersArchive() {
        let index = InMemoryGroupSearchIndex()
        let parents = group(0x01)
        let brothers = group(0x02)
        index.upsert(document(group: parents, id: "p", caption: "grandma at the beach"))
        index.upsert(document(group: brothers, id: "b", caption: "bike repair"))

        let fromParents = index.search(ArchiveSearchQuery(text: "grandma beach", groupIDs: [parents]))
        let fromBrothers = index.search(ArchiveSearchQuery(text: "grandma beach", groupIDs: [brothers]))
        let fromBoth = index.search(ArchiveSearchQuery(text: "grandma", groupIDs: [parents, brothers]))

        #expect(fromParents.map(\.document.messageID) == ["p"])
        #expect(fromBrothers.isEmpty)
        #expect(fromBoth.map(\.document.messageID) == ["p"])
    }

    @Test func soloGroupIsSearchableWithNoPeers() {
        let index = InMemoryGroupSearchIndex()
        let solo = group(0x03)
        index.upsert(document(
            group: solo,
            id: "note",
            kind: .document,
            caption: "tax receipt 2024"
        ))
        let hits = index.search(ArchiveSearchQuery(text: "receipt", groupIDs: [solo], kind: .document))
        #expect(hits.map(\.document.messageID) == ["note"])
        #expect(index.search(ArchiveSearchQuery(text: "receipt", groupIDs: [])).isEmpty)
    }

    @Test func filtersBySenderDateAndPlace() {
        let index = InMemoryGroupSearchIndex()
        let household = group(0x04)
        index.upsert(document(
            group: household,
            id: "early",
            sender: "Bo",
            when: 100,
            place: "kitchen",
            caption: "birthday cake"
        ))
        index.upsert(document(
            group: household,
            id: "later",
            kind: .photo,
            sender: "Ada",
            when: 900,
            place: "beach",
            caption: "birthday cake"
        ))
        let query = ArchiveSearchQuery(
            text: "birthday",
            groupIDs: [household],
            kind: .photo,
            sender: "Ada",
            place: "beach",
            startMs: 500,
            endMs: 1_000
        )
        #expect(index.search(query).map(\.document.messageID) == ["later"])
    }

    @Test func wipingOneGroupLeavesTheOther() {
        let index = InMemoryGroupSearchIndex()
        let first = group(0x05)
        let second = group(0x06)
        index.upsert(document(group: first, id: "a", caption: "shared word picnic"))
        index.upsert(document(group: second, id: "b", caption: "shared word picnic"))
        index.wipe(groupID: first)
        #expect(index.search(ArchiveSearchQuery(text: "picnic", groupIDs: [first])).isEmpty)
        #expect(index.search(ArchiveSearchQuery(text: "picnic", groupIDs: [second])).count == 1)
    }

    @Test func archiveManifestsStayPartitioned() {
        let store = FamilyArchiveStore(directory: nil, key: SymmetricKey(size: .bits256))
        let first = group(0x11)
        let second = group(0x22)
        _ = store.merge(record(group: first, id: "only-first", text: "parents"))
        _ = store.merge(record(group: second, id: "only-second", text: "brothers"))
        #expect(store.manifest(for: first).map(\.messageID) == ["only-first"])
        #expect(store.manifest(for: second).map(\.messageID) == ["only-second"])
        #expect(store.record(familyID: second, messageID: "only-first") == nil)
    }

    private func record(group: Data, id: String, text: String) -> FamilyArchiveRecord {
        FamilyArchiveRecord(
            familyID: group,
            messageID: id,
            timestampMs: 1,
            senderFingerprint: "fp",
            senderNickname: "Ada",
            kind: .text,
            text: text
        )
    }
}
