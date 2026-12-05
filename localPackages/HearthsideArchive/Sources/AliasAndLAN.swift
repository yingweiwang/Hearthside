//
// AliasAndLAN.swift
// HearthsideArchive
//
// Display-name rules and the same-Wi-Fi frame codec. Neither type touches
// the network. A private alias never appears in a frame.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Crypto
import Foundation

public struct AliasResolution: Equatable, Sendable {
    public var displayName: String
    public var sharedName: String
    public var privateAlias: String?
    public var fingerprint: String

    public var showsPrivateOverride: Bool {
        guard let privateAlias, !privateAlias.isEmpty else { return false }
        return privateAlias != sharedName
    }
}

public enum AliasResolver {
    public static let maxNameLength = 40

    public static func resolve(
        fingerprint: String,
        globalNickname: String,
        sharedGroupName: String?,
        privateAlias: String?
    ) -> AliasResolution {
        let shared = cleaned(sharedGroupName) ?? cleaned(globalNickname) ?? shortFingerprint(fingerprint)
        let alias = cleaned(privateAlias)
        return AliasResolution(
            displayName: alias ?? shared,
            sharedName: shared,
            privateAlias: alias,
            fingerprint: fingerprint
        )
    }

    public static func cleaned(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNameLength))
    }

    public static func shortFingerprint(_ fingerprint: String) -> String {
        let hex = fingerprint.lowercased().filter(\.isHexDigit)
        guard !hex.isEmpty else { return "unknown" }
        return String(hex.prefix(8))
    }
}

public enum GroupAliasAnnouncement {
    public static let markerPrefix = "[hearthside-alias:v1:"
    public static let markerSuffix = "]"

    public static func marker(fingerprint: String, displayName: String) -> String? {
        guard let name = AliasResolver.cleaned(displayName),
              let fingerprintData = fingerprint.data(using: .utf8),
              fingerprintData.count <= 80,
              let nameData = name.data(using: .utf8) else { return nil }
        var body = Data([UInt8(fingerprintData.count)])
        body.append(fingerprintData)
        body.append(UInt8(nameData.count))
        body.append(nameData)
        return markerPrefix + FamilyArchiveBase64URL.encode(body) + markerSuffix
    }

    public static func parse(_ content: String) -> (fingerprint: String, displayName: String)? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(markerPrefix), trimmed.hasSuffix(markerSuffix) else { return nil }
        let payload = String(trimmed.dropFirst(markerPrefix.count).dropLast(markerSuffix.count))
        guard let data = FamilyArchiveBase64URL.decode(payload), !data.isEmpty else { return nil }
        var offset = 0
        let fingerprintLength = Int(data[data.startIndex])
        offset += 1
        guard fingerprintLength > 0, data.count >= offset + fingerprintLength + 1 else { return nil }
        let fingerprintBytes = data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + fingerprintLength))
        offset += fingerprintLength
        let nameLength = Int(data[data.startIndex + offset])
        offset += 1
        guard nameLength > 0, data.count == offset + nameLength,
              let fingerprint = String(data: fingerprintBytes, encoding: .utf8),
              let name = String(data: data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + nameLength)), encoding: .utf8),
              let cleaned = AliasResolver.cleaned(name) else { return nil }
        return (fingerprint, cleaned)
    }
}

public enum LANFrame: Equatable, Sendable {
    case hello(noisePublicKey: Data, signingPublicKey: Data)
    case challenge(Data)
    case signature(Data)
    case groupEnvelope(Data)
    case fileHeader(LANFileHeader)
    case fileChunk(id: String, index: UInt32, bytes: Data)
}

public struct LANFileHeader: Equatable, Sendable {
    public var transferID: String
    public var messageID: String
    public var groupID: Data
    public var fileName: String
    public var mimeType: String
    public var totalBytes: UInt32

    public init(transferID: String, messageID: String, groupID: Data, fileName: String, mimeType: String, totalBytes: UInt32) {
        self.transferID = transferID
        self.messageID = messageID
        self.groupID = groupID
        self.fileName = fileName
        self.mimeType = mimeType
        self.totalBytes = totalBytes
    }
}

public enum LANFrameCodec {
    public static let maxFrameBytes = 256 * 1024
    private static let magic = Data("HSLA".utf8)

    public static func encode(_ frame: LANFrame) -> Data? {
        var body = Data()
        switch frame {
        case .hello(let noise, let signing):
            guard noise.count == 32, signing.count == 32 else { return nil }
            body.append(1)
            body.append(noise)
            body.append(signing)
        case .challenge(let nonce):
            guard nonce.count == 32 else { return nil }
            body.append(2)
            body.append(nonce)
        case .signature(let signature):
            guard signature.count == 64 else { return nil }
            body.append(3)
            body.append(signature)
        case .groupEnvelope(let payload):
            guard payload.count <= maxFrameBytes - 16 else { return nil }
            body.append(4)
            appendLength(UInt32(payload.count), into: &body)
            body.append(payload)
        case .fileHeader(let header):
            guard header.groupID.count == 16 else { return nil }
            body.append(5)
            guard appendShort(header.transferID, into: &body),
                  appendShort(header.messageID, into: &body) else { return nil }
            body.append(header.groupID)
            guard appendShort(header.fileName, into: &body),
                  appendShort(header.mimeType, into: &body) else { return nil }
            appendLength(header.totalBytes, into: &body)
        case .fileChunk(let id, let index, let bytes):
            guard bytes.count <= 64 * 1024 else { return nil }
            body.append(6)
            guard appendShort(id, into: &body) else { return nil }
            appendLength(index, into: &body)
            appendLength(UInt32(bytes.count), into: &body)
            body.append(bytes)
        }
        guard body.count + 4 <= maxFrameBytes else { return nil }
        var framed = Data()
        appendLength(UInt32(body.count), into: &framed)
        framed.append(body)
        return framed
    }

    public static func decode(_ framed: Data) -> LANFrame? {
        guard framed.count >= 5 else { return nil }
        let length = readLength(framed, at: 0)
        guard length + 4 == framed.count else { return nil }
        let body = framed.subdata(in: (framed.startIndex + 4)..<framed.endIndex)
        guard let type = body.first else { return nil }
        let rest = body.dropFirst()
        switch type {
        case 1:
            guard rest.count == 64 else { return nil }
            return .hello(
                noisePublicKey: Data(rest.prefix(32)),
                signingPublicKey: Data(rest.dropFirst(32))
            )
        case 2:
            guard rest.count == 32 else { return nil }
            return .challenge(Data(rest))
        case 3:
            guard rest.count == 64 else { return nil }
            return .signature(Data(rest))
        case 4:
            guard rest.count >= 4 else { return nil }
            let size = Int(readLength(Data(rest), at: 0))
            guard rest.count == 4 + size else { return nil }
            return .groupEnvelope(Data(rest.dropFirst(4)))
        case 5:
            return decodeFileHeader(Data(rest))
        case 6:
            return decodeFileChunk(Data(rest))
        default:
            return nil
        }
    }

    public static func fingerprint(forNoisePublicKey key: Data) -> String {
        FamilyArchiveCrypto.sha256(key).hexLowercased()
    }

    private static func decodeFileHeader(_ data: Data) -> LANFrame? {
        var offset = 0
        guard let transfer = readShort(data, offset: &offset),
              let message = readShort(data, offset: &offset),
              data.count >= offset + 16 else { return nil }
        let group = data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + 16))
        offset += 16
        guard let name = readShort(data, offset: &offset),
              let mime = readShort(data, offset: &offset),
              data.count == offset + 4 else { return nil }
        let size = readLength(data, at: offset)
        return .fileHeader(LANFileHeader(
            transferID: transfer,
            messageID: message,
            groupID: group,
            fileName: name,
            mimeType: mime,
            totalBytes: size
        ))
    }

    private static func decodeFileChunk(_ data: Data) -> LANFrame? {
        var offset = 0
        guard let id = readShort(data, offset: &offset),
              data.count >= offset + 8 else { return nil }
        let index = readLength(data, at: offset)
        offset += 4
        let size = Int(readLength(data, at: offset))
        offset += 4
        guard data.count == offset + size else { return nil }
        return .fileChunk(id: id, index: index, bytes: data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + size)))
    }

    private static func appendLength(_ value: UInt32, into data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readLength(_ data: Data, at offset: Int) -> UInt32 {
        let start = data.startIndex + offset
        let bytes = data[start..<(start + 4)]
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func appendShort(_ value: String, into data: inout Data) -> Bool {
        guard let bytes = value.data(using: .utf8), bytes.count <= 120 else { return false }
        data.append(UInt8(bytes.count))
        data.append(bytes)
        return true
    }

    private static func readShort(_ data: Data, offset: inout Int) -> String? {
        guard data.count > offset else { return nil }
        let length = Int(data[data.startIndex + offset])
        offset += 1
        guard length > 0, data.count >= offset + length else { return nil }
        let bytes = data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + length))
        offset += length
        return String(data: bytes, encoding: .utf8)
    }
}

public struct LANStreamDecoder {
    private var buffer = Data()
    public init() {}

    public mutating func append(_ data: Data) -> [Data] {
        buffer.append(data)
        var frames: [Data] = []
        while buffer.count >= 4 {
            let length = buffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard length > 0, length <= UInt32(LANFrameCodec.maxFrameBytes) else {
                buffer.removeAll()
                return frames
            }
            let total = 4 + Int(length)
            guard buffer.count >= total else { break }
            frames.append(buffer.prefix(total))
            buffer.removeFirst(total)
        }
        return frames
    }
}

public struct LANMemberKey: Equatable, Sendable {
    public var fingerprint: String
    public var signingPublicKey: Data

    public init(fingerprint: String, signingPublicKey: Data) {
        self.fingerprint = fingerprint
        self.signingPublicKey = signingPublicKey
    }
}

public enum LANAdmission {
    /// A hello is accepted only when the claimed fingerprint is the SHA-256 of
    /// the noise key and that signing key is already pinned for a group member
    /// or contact. Nicknames and group ids are not part of the check.
    public static func accepts(
        noisePublicKey: Data,
        signingPublicKey: Data,
        members: [LANMemberKey]
    ) -> LANMemberKey? {
        guard noisePublicKey.count == 32, signingPublicKey.count == 32 else { return nil }
        let fingerprint = LANFrameCodec.fingerprint(forNoisePublicKey: noisePublicKey)
        return members.first {
            $0.fingerprint.lowercased() == fingerprint && $0.signingPublicKey == signingPublicKey
        }
    }
}

public enum LANSessionEvent: Equatable, Sendable {
    case send(Data)
    case authenticated(fingerprint: String)
    case groupEnvelope(Data)
    case fileHeader(LANFileHeader)
    case fileChunk(id: String, index: UInt32, bytes: Data)
    case failed
}

public struct LANLocalIdentity: Equatable {
    public var noisePublicKey: Data
    public var signingPublicKey: Data
    public var signatureForChallenge: (Data) -> Data?

    public init(
        noisePublicKey: Data,
        signingPublicKey: Data,
        signatureForChallenge: @escaping (Data) -> Data?
    ) {
        self.noisePublicKey = noisePublicKey
        self.signingPublicKey = signingPublicKey
        self.signatureForChallenge = signatureForChallenge
    }

    public static func == (lhs: LANLocalIdentity, rhs: LANLocalIdentity) -> Bool {
        lhs.noisePublicKey == rhs.noisePublicKey && lhs.signingPublicKey == rhs.signingPublicKey
    }
}

public final class LANSession {
    private let local: LANLocalIdentity
    private var members: [LANMemberKey]
    private var authenticatedFingerprint: String?
    private var expectingSignatureFrom: String?
    private var pendingChallenge: Data?
    private let makeChallenge: () -> Data

    public init(local: LANLocalIdentity, members: [LANMemberKey], makeChallenge: @escaping () -> Data = {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }) {
        self.local = local
        self.members = members
        self.makeChallenge = makeChallenge
    }

    public func replaceMembers(_ members: [LANMemberKey]) {
        self.members = members
    }

    public var isAuthenticated: Bool { authenticatedFingerprint != nil }

    public func start() -> [LANSessionEvent] {
        guard let frame = LANFrameCodec.encode(.hello(
            noisePublicKey: local.noisePublicKey,
            signingPublicKey: local.signingPublicKey
        )) else { return [.failed] }
        return [.send(frame)]
    }

    public func receive(_ framed: Data) -> [LANSessionEvent] {
        guard let frame = LANFrameCodec.decode(framed) else { return [.failed] }
        switch frame {
        case .hello(let noise, let signing):
            guard authenticatedFingerprint == nil,
                  let member = LANAdmission.accepts(
                    noisePublicKey: noise,
                    signingPublicKey: signing,
                    members: members
                  ) else { return [.failed] }
            let challenge = makeChallenge()
            pendingChallenge = challenge
            expectingSignatureFrom = member.fingerprint
            guard let encoded = LANFrameCodec.encode(.challenge(challenge)) else { return [.failed] }
            return [.send(encoded)]
        case .challenge(let nonce):
            guard nonce.count == 32,
                  let signature = local.signatureForChallenge(nonce),
                  signature.count == 64,
                  let encoded = LANFrameCodec.encode(.signature(signature)) else { return [.failed] }
            return [.send(encoded)]
        case .signature(let signature):
            guard let challenge = pendingChallenge,
                  let fingerprint = expectingSignatureFrom,
                  let member = members.first(where: { $0.fingerprint == fingerprint }),
                  LANHandshake.verify(
                    signature: signature,
                    challenge: challenge,
                    signingPublicKey: member.signingPublicKey
                  ) else { return [.failed] }
            pendingChallenge = nil
            expectingSignatureFrom = nil
            authenticatedFingerprint = fingerprint
            return [.authenticated(fingerprint: fingerprint)]
        case .groupEnvelope(let payload):
            guard isAuthenticated else { return [] }
            return [.groupEnvelope(payload)]
        case .fileHeader(let header):
            guard isAuthenticated else { return [] }
            return [.fileHeader(header)]
        case .fileChunk(let id, let index, let bytes):
            guard isAuthenticated else { return [] }
            return [.fileChunk(id: id, index: index, bytes: bytes)]
        }
    }
}

public enum LANHandshake {
    public static func verify(signature: Data, challenge: Data, signingPublicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: signingPublicKey) else { return false }
        return key.isValidSignature(signature, for: challenge)
    }
}
