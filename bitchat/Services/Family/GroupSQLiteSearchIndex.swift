//
// GroupSQLiteSearchIndex.swift
// bitchat
//
// SQLite FTS5 index for group messages, photos, and documents. Rows always
// carry a group id. The database is sealed with ChaCha20-Poly1305 under a
// Keychain key when the app is idle or wiped, same idea as the archive.
// While it is open, iOS file protection covers the working file.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import CryptoKit
import Foundation
import HearthsideArchive
import SQLite3

final class GroupSQLiteSearchIndex: @unchecked Sendable {
    static let shared = GroupSQLiteSearchIndex()

    private let lock = NSLock()
    private var db: OpaquePointer?
    private var usesFTS = false
    private var key: SymmetricKey
    private let directory: URL?
    private let sqliteDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private init() {
        let keychain = KeychainManager.makeDefault()
        if let existing = keychain.getIdentityKey(forKey: "hearthside.groupSearchIndexKey"), existing.count == 32 {
            key = SymmetricKey(data: existing)
        } else {
            let fresh = SymmetricKey(size: .bits256)
            let raw = fresh.withUnsafeBytes { Data($0) }
            _ = keychain.saveIdentityKey(raw, forKey: "hearthside.groupSearchIndexKey")
            key = fresh
        }
        directory = Self.makeDirectory()
    }

    func upsert(_ document: ArchiveSearchDocument) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = openLocked() else { return }
        let group = document.groupID.hexLowercased()
        let rowid = deleteRowLocked(db: db, group: group, messageID: document.messageID)
        if let rowid, usesFTS {
            deleteFTSLocked(db: db, rowid: rowid, document: document)
        }
        let sql = """
        INSERT INTO docs (group_id, message_id, kind, sender, created_ms, place, body, embedding)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, group)
        bindText(statement, 2, document.messageID)
        bindText(statement, 3, document.kind.rawValue)
        bindText(statement, 4, document.sender)
        sqlite3_bind_int64(statement, 5, Int64(bitPattern: document.createdAtMs))
        bindText(statement, 6, document.place)
        bindText(statement, 7, document.searchableText)
        let embedding = document.embedding.withUnsafeBufferPointer { Data(buffer: $0) }
        _ = embedding.withUnsafeBytes { raw in
            sqlite3_bind_blob(statement, 8, raw.baseAddress, Int32(raw.count), sqliteDestructor)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { return }
        if usesFTS {
            let inserted = sqlite3_last_insert_rowid(db)
            insertFTSLocked(db: db, rowid: inserted, document: document)
        }
    }

    func search(_ query: ArchiveSearchQuery) -> [ArchiveSearchHit] {
        lock.lock()
        defer { lock.unlock() }
        guard let db = openLocked(), !query.groupIDs.isEmpty else { return [] }
        let groups = Set(query.groupIDs.map { $0.hexLowercased() })
        let candidates = fetchLocked(db: db, query: query, groups: groups)
        return candidates.compactMap { document in
            guard let score = ArchiveSearchRanking.score(document: document, query: query) else { return nil }
            return ArchiveSearchHit(document: document, score: score)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.document.createdAtMs > rhs.document.createdAtMs
        }
    }

    func seal() {
        lock.lock()
        defer { lock.unlock() }
        sealLocked()
    }

    func wipe() {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        let keychain = KeychainManager.makeDefault()
        _ = keychain.deleteIdentityKey(forKey: "hearthside.groupSearchIndexKey")
        key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        _ = keychain.saveIdentityKey(raw, forKey: "hearthside.groupSearchIndexKey")
    }

    // MARK: SQLite

    private func openLocked() -> OpaquePointer? {
        if let db { return db }
        guard let directory else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let working = directory.appendingPathComponent("search.sqlite")
        let sealed = directory.appendingPathComponent("search.sqlite.sealed")
        if !FileManager.default.fileExists(atPath: working.path),
           FileManager.default.fileExists(atPath: sealed.path) {
            guard unseal(sealed, to: working) else { return nil }
        }
        var handle: OpaquePointer?
        guard sqlite3_open(working.path, &handle) == SQLITE_OK, let handle else { return nil }
        db = handle
        createSchemaLocked(handle)
        protect(working)
        return handle
    }

    private func createSchemaLocked(_ db: OpaquePointer) {
        let create = """
        CREATE TABLE IF NOT EXISTS docs (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          group_id TEXT NOT NULL,
          message_id TEXT NOT NULL,
          kind TEXT NOT NULL,
          sender TEXT NOT NULL,
          created_ms INTEGER NOT NULL,
          place TEXT NOT NULL,
          body TEXT NOT NULL,
          embedding BLOB NOT NULL,
          UNIQUE(group_id, message_id)
        );
        CREATE INDEX IF NOT EXISTS docs_group_time ON docs(group_id, created_ms);
        """
        sqlite3_exec(db, create, nil, nil, nil)
        let fts = """
        CREATE VIRTUAL TABLE IF NOT EXISTS docs_fts USING fts5(
          body, sender, place, content='docs', content_rowid='id'
        );
        """
        usesFTS = sqlite3_exec(db, fts, nil, nil, nil) == SQLITE_OK
    }

    private func fetchLocked(
        db: OpaquePointer,
        query: ArchiveSearchQuery,
        groups: Set<String>
    ) -> [ArchiveSearchDocument] {
        let tokens = ArchiveSearchRanking.tokens(in: query.text)
        if usesFTS, !tokens.isEmpty {
            let match = tokens.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"" }.joined(separator: " ")
            let sql = """
            SELECT docs.group_id, docs.message_id, docs.kind, docs.sender, docs.created_ms,
                   docs.place, docs.body, docs.embedding
            FROM docs JOIN docs_fts ON docs.id = docs_fts.rowid
            WHERE docs_fts MATCH ?
            """
            let matched = rows(db: db, sql: sql, match: match, groups: groups)
            if !matched.isEmpty { return matched }
        }
        let sql = """
        SELECT group_id, message_id, kind, sender, created_ms, place, body, embedding FROM docs
        """
        return rows(db: db, sql: sql, match: nil, groups: groups)
    }

    private func rows(
        db: OpaquePointer,
        sql: String,
        match: String?,
        groups: Set<String>
    ) -> [ArchiveSearchDocument] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        if let match {
            bindText(statement, 1, match)
        }
        var documents: [ArchiveSearchDocument] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let groupHex = columnText(statement, 0),
                  groups.contains(groupHex),
                  let groupID = Data(hexString: groupHex),
                  let messageID = columnText(statement, 1),
                  let kindRaw = columnText(statement, 2),
                  let kind = ArchiveItemKind(rawValue: kindRaw),
                  let sender = columnText(statement, 3) else { continue }
            let created = UInt64(bitPattern: sqlite3_column_int64(statement, 4))
            let place = columnText(statement, 5) ?? ""
            let body = columnText(statement, 6) ?? ""
            let embedding = columnFloats(statement, 7)
            documents.append(ArchiveSearchDocument(
                groupID: groupID,
                messageID: messageID,
                kind: kind,
                sender: sender,
                createdAtMs: created,
                place: place,
                caption: body,
                embedding: embedding
            ))
        }
        return documents
    }

    private func deleteRowLocked(db: OpaquePointer, group: String, messageID: String) -> Int64? {
        let sql = "SELECT id FROM docs WHERE group_id = ? AND message_id = ?"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, group)
        bindText(statement, 2, messageID)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        let rowid = sqlite3_column_int64(statement, 0)
        var deleteStatement: OpaquePointer?
        let deleteSQL = "DELETE FROM docs WHERE id = ?"
        guard sqlite3_prepare_v2(db, deleteSQL, -1, &deleteStatement, nil) == SQLITE_OK else { return rowid }
        sqlite3_bind_int64(deleteStatement, 1, rowid)
        _ = sqlite3_step(deleteStatement)
        sqlite3_finalize(deleteStatement)
        return rowid
    }

    private func deleteFTSLocked(db: OpaquePointer, rowid: Int64, document: ArchiveSearchDocument) {
        let sql = "INSERT INTO docs_fts(docs_fts, rowid, body, sender, place) VALUES('delete', ?, ?, ?, ?)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, rowid)
        bindText(statement, 2, document.searchableText)
        bindText(statement, 3, document.sender)
        bindText(statement, 4, document.place)
        _ = sqlite3_step(statement)
    }

    private func insertFTSLocked(db: OpaquePointer, rowid: Int64, document: ArchiveSearchDocument) {
        let sql = "INSERT INTO docs_fts(rowid, body, sender, place) VALUES (?, ?, ?, ?)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, rowid)
        bindText(statement, 2, document.searchableText)
        bindText(statement, 3, document.sender)
        bindText(statement, 4, document.place)
        _ = sqlite3_step(statement)
    }

    private func sealLocked() {
        guard let db else { return }
        sqlite3_close(db)
        self.db = nil
        guard let directory else { return }
        let working = directory.appendingPathComponent("search.sqlite")
        let sealed = directory.appendingPathComponent("search.sqlite.sealed")
        guard let plaintext = try? Data(contentsOf: working),
              let box = try? ChaChaPoly.seal(plaintext, using: key),
              let combined = box.combined else { return }
        try? combined.write(to: sealed, options: writingOptions)
        try? FileManager.default.removeItem(at: working)
        protect(sealed)
    }

    private func closeLocked() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private func unseal(_ sealed: URL, to working: URL) -> Bool {
        guard let combined = try? Data(contentsOf: sealed),
              let box = try? ChaChaPoly.SealedBox(combined: combined),
              let plaintext = try? ChaChaPoly.open(box, using: key) else { return false }
        do {
            try plaintext.write(to: working, options: writingOptions)
            return true
        } catch {
            return false
        }
    }

    private func bindText(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        _ = value.withCString { cString in
            sqlite3_bind_text(statement, index, cString, -1, sqliteDestructor)
        }
    }

    private func columnText(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self))
    }

    private func columnFloats(_ statement: OpaquePointer?, _ index: Int32) -> [Float] {
        guard let pointer = sqlite3_column_blob(statement, index) else { return [] }
        let count = Int(sqlite3_column_bytes(statement, index)) / MemoryLayout<Float>.size
        let buffer = pointer.bindMemory(to: Float.self, capacity: count)
        return Array(UnsafeBufferPointer(start: buffer, count: count))
    }

    private var writingOptions: Data.WritingOptions {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        return options
    }

    private func protect(_ url: URL) {
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    private static func makeDirectory() -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        return base
            .appendingPathComponent("hearthside-family-archive", isDirectory: true)
            .appendingPathComponent("search", isDirectory: true)
    }
}
