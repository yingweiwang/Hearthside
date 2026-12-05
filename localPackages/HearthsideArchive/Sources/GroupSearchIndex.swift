//
// GroupSearchIndex.swift
// HearthsideArchive
//
// On-device search over one person's groups. Every document is stamped with
// its group id. A query that does not name a group sees nothing, and a query
// for group A never returns group B.
//
// Text is embedded with a local hashed-token vector so tests and offline
// devices can rank "birthday cake" against captions, tags, and OCR without a
// neural model. A Core ML text encoder can replace `ArchiveEmbeddings.current`
// later. Apple's MobileCLIP weights are research-only and are not bundled.
//
// Face naming is intentionally not implemented. `FaceIdentityClustering` is
// the extension point: feature prints can be observed now and named later.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Foundation

public enum ArchiveItemKind: String, Codable, Sendable, CaseIterable {
    case chat
    case photo
    case document
}

public struct ArchiveSearchDocument: Codable, Equatable, Sendable {
    public var groupID: Data
    public var messageID: String
    public var kind: ArchiveItemKind
    public var sender: String
    public var createdAtMs: UInt64
    public var place: String
    public var caption: String
    public var recognizedText: String
    public var tags: [String]
    public var embedding: [Float]

    public init(
        groupID: Data,
        messageID: String,
        kind: ArchiveItemKind,
        sender: String,
        createdAtMs: UInt64,
        place: String = "",
        caption: String = "",
        recognizedText: String = "",
        tags: [String] = [],
        embedding: [Float] = []
    ) {
        self.groupID = groupID
        self.messageID = messageID
        self.kind = kind
        self.sender = sender
        self.createdAtMs = createdAtMs
        self.place = place
        self.caption = caption
        self.recognizedText = recognizedText
        self.tags = tags
        self.embedding = embedding
    }

    public var searchableText: String {
        ([caption, recognizedText, sender, place] + tags)
            .joined(separator: " ")
    }
}

public struct ArchiveSearchQuery: Equatable, Sendable {
    public var text: String
    public var groupIDs: [Data]
    public var kind: ArchiveItemKind?
    public var sender: String?
    public var place: String?
    public var startMs: UInt64?
    public var endMs: UInt64?

    public init(
        text: String = "",
        groupIDs: [Data],
        kind: ArchiveItemKind? = nil,
        sender: String? = nil,
        place: String? = nil,
        startMs: UInt64? = nil,
        endMs: UInt64? = nil
    ) {
        self.text = text
        self.groupIDs = groupIDs
        self.kind = kind
        self.sender = sender
        self.place = place
        self.startMs = startMs
        self.endMs = endMs
    }
}

public struct ArchiveSearchHit: Equatable, Sendable {
    public var document: ArchiveSearchDocument
    public var score: Float

    public init(document: ArchiveSearchDocument, score: Float) {
        self.document = document
        self.score = score
    }

    public var stableID: String {
        document.groupID.hexLowercased() + "|" + document.messageID
    }
}

public enum ArchiveEmbeddings {
    public static let dimensions = 64
    /// Replaced at launch when a permissively licensed Core ML encoder is
    /// present in Application Support. Never set this to a research-only model.
    public static var current: any ArchiveTextEmbedding = LexicalTokenEmbedding()

    public static func embed(_ text: String) -> [Float] {
        current.embed(text)
    }

    public static func cosine(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return 0 }
        var dot: Float = 0
        var left: Float = 0
        var right: Float = 0
        for index in lhs.indices {
            dot += lhs[index] * rhs[index]
            left += lhs[index] * lhs[index]
            right += rhs[index] * rhs[index]
        }
        let denom = (left * right).squareRoot()
        guard denom > 0 else { return 0 }
        return dot / denom
    }
}

public protocol ArchiveTextEmbedding: Sendable {
    func embed(_ text: String) -> [Float]
}

public struct LexicalTokenEmbedding: ArchiveTextEmbedding, Sendable {
    public init() {}

    public func embed(_ text: String) -> [Float] {
        var vector = [Float](repeating: 0, count: ArchiveEmbeddings.dimensions)
        for token in ArchiveSearchRanking.tokens(in: text) {
            let bucket = Int(ArchiveSearchRanking.stableHash(token) % UInt64(ArchiveEmbeddings.dimensions))
            vector[bucket] += 1
        }
        let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return vector }
        return vector.map { $0 / norm }
    }
}

public enum ArchiveSearchRanking {
    public static let semanticMinimum: Float = 0.42

    public static func tokens(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 2 }
    }

    public static func stableHash(_ token: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in token.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    /// `nil` when the document is outside the query's groups or filters,
    /// or when the text matches neither the words nor the embedding.
    public static func score(
        document: ArchiveSearchDocument,
        query: ArchiveSearchQuery
    ) -> Float? {
        guard query.groupIDs.contains(document.groupID) else { return nil }
        if let kind = query.kind, document.kind != kind { return nil }
        if let sender = query.sender?.trimmingCharacters(in: .whitespacesAndNewlines), !sender.isEmpty {
            guard document.sender.range(of: sender, options: .caseInsensitive) != nil else { return nil }
        }
        if let place = query.place?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty {
            guard document.place.range(of: place, options: .caseInsensitive) != nil else { return nil }
        }
        if let start = query.startMs, document.createdAtMs < start { return nil }
        if let end = query.endMs, document.createdAtMs > end { return nil }

        let queryTokens = tokens(in: query.text)
        guard !queryTokens.isEmpty else { return 0.01 }
        let haystack = Set(tokens(in: document.searchableText))
        let overlap = queryTokens.filter { haystack.contains($0) }.count
        let coverage = Float(overlap) / Float(queryTokens.count)
        let similarity = cosine(document.embedding, embedQuery(query.text))
        guard coverage > 0 || similarity >= semanticMinimum else { return nil }
        return coverage + similarity
    }

    private static func cosine(_ lhs: [Float], _ rhs: [Float]) -> Float {
        ArchiveEmbeddings.cosine(lhs, rhs)
    }

    private static func embedQuery(_ text: String) -> [Float] {
        let embedded = ArchiveEmbeddings.embed(text)
        if embedded.count == ArchiveEmbeddings.dimensions { return embedded }
        return LexicalTokenEmbedding().embed(text)
    }
}

public final class InMemoryGroupSearchIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var documents: [String: ArchiveSearchDocument] = [:]

    public init() {}

    public func upsert(_ document: ArchiveSearchDocument) {
        lock.lock()
        documents[Self.key(document.groupID, document.messageID)] = document
        lock.unlock()
    }

    public func search(_ query: ArchiveSearchQuery) -> [ArchiveSearchHit] {
        lock.lock()
        let values = Array(documents.values)
        lock.unlock()
        return values.compactMap { document in
            guard let score = ArchiveSearchRanking.score(document: document, query: query) else { return nil }
            return ArchiveSearchHit(document: document, score: score)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.document.createdAtMs > rhs.document.createdAtMs
        }
    }

    public func wipe(groupID: Data?) {
        lock.lock()
        if let groupID {
            let prefix = groupID.hexLowercased() + "|"
            documents = documents.filter { !$0.key.hasPrefix(prefix) }
        } else {
            documents.removeAll()
        }
        lock.unlock()
    }

    public static func key(_ groupID: Data, _ messageID: String) -> String {
        groupID.hexLowercased() + "|" + messageID
    }
}

public struct FaceObservationNote: Equatable, Sendable {
    public var groupID: Data
    public var messageID: String
    public var featurePrint: Data

    public init(groupID: Data, messageID: String, featurePrint: Data) {
        self.groupID = groupID
        self.messageID = messageID
        self.featurePrint = featurePrint
    }
}

/// Extension point for naming people. The default store records nothing and
/// names nobody. A later pass can cluster `featurePrint` values per group
/// and let members label a cluster ("Grandma"). Prints must not leave the group.
public protocol FaceIdentityClustering: Sendable {
    func observe(_ note: FaceObservationNote)
    func name(matching featurePrint: Data, in groupID: Data) -> String?
}

public struct UnnamedFaceStore: FaceIdentityClustering, Sendable {
    public init() {}
    public func observe(_ note: FaceObservationNote) {}
    public func name(matching featurePrint: Data, in groupID: Data) -> String? { nil }
}

extension Data {
    public func hexLowercased() -> String {
        map { String(format: "%02x", $0) }.joined()
    }
}
