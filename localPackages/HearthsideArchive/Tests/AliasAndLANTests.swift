//
// AliasAndLANTests.swift
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Crypto
import Foundation
import Testing
@testable import HearthsideArchive

struct AliasAndLANTests {
    @Test func privateAliasOverridesSharedNameAndKeepsTheFingerprint() {
        let resolved = AliasResolver.resolve(
            fingerprint: "aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899",
            globalNickname: "Yingwei",
            sharedGroupName: "Dad",
            privateAlias: "Grandma"
        )
        #expect(resolved.displayName == "Grandma")
        #expect(resolved.sharedName == "Dad")
        #expect(resolved.showsPrivateOverride)
        #expect(resolved.fingerprint.hasPrefix("aabbccdd"))
    }

    @Test func sharedGroupNameBeatsTheGlobalNickname() {
        let resolved = AliasResolver.resolve(
            fingerprint: "aa",
            globalNickname: "Yingwei",
            sharedGroupName: "Dad",
            privateAlias: "  "
        )
        #expect(resolved.displayName == "Dad")
        #expect(!resolved.showsPrivateOverride)
    }

    @Test func differentGroupsCanCarryDifferentSharedNames() {
        let parents = AliasResolver.resolve(
            fingerprint: "aa",
            globalNickname: "Yingwei",
            sharedGroupName: "Dad",
            privateAlias: nil
        )
        let brothers = AliasResolver.resolve(
            fingerprint: "aa",
            globalNickname: "Yingwei",
            sharedGroupName: "Yingwei",
            privateAlias: nil
        )
        #expect(parents.displayName == "Dad")
        #expect(brothers.displayName == "Yingwei")
    }

    @Test func aliasAnnouncementRoundTripsAndIgnoresOtherText() {
        let marker = GroupAliasAnnouncement.marker(fingerprint: "abc123", displayName: "Dad")
        #expect(marker?.contains("Dad") == false)
        let parsed = GroupAliasAnnouncement.parse(marker ?? "")
        #expect(parsed?.fingerprint == "abc123")
        #expect(parsed?.displayName == "Dad")
        #expect(GroupAliasAnnouncement.parse("hello") == nil)
    }

    @Test func lanHelloDoesNotCarryANameAndHandshakeProvesTheSigningKey() throws {
        let key = Curve25519.Signing.PrivateKey()
        let noise = Data((0..<32).map { _ in UInt8(7) })
        let fingerprint = LANFrameCodec.fingerprint(forNoisePublicKey: noise)
        let member = LANMemberKey(fingerprint: fingerprint, signingPublicKey: key.publicKey.rawRepresentation)
        let challenge = Data(repeating: 9, count: 32)
        let local = LANLocalIdentity(
            noisePublicKey: noise,
            signingPublicKey: key.publicKey.rawRepresentation,
            signatureForChallenge: { data in try? key.signature(for: data) }
        )
        let session = LANSession(local: local, members: [member], makeChallenge: { challenge })
        let hello = try #require(LANFrameCodec.encode(.hello(
            noisePublicKey: noise,
            signingPublicKey: key.publicKey.rawRepresentation
        )))
        #expect(!String(decoding: hello, as: UTF8.self).contains("Dad"))
        #expect(!String(decoding: hello, as: UTF8.self).contains("group"))
        let events = session.receive(hello)
        #expect(events.contains { if case .send = $0 { return true }; return false })
        #expect(!session.isAuthenticated)
        let signature = try key.signature(for: challenge)
        let signed = try #require(LANFrameCodec.encode(.signature(signature)))
        let verified = session.receive(signed)
        #expect(verified == [.authenticated(fingerprint: fingerprint)])
        #expect(session.isAuthenticated)

        let envelope = Data("secret-group-bytes".utf8)
        let framed = try #require(LANFrameCodec.encode(.groupEnvelope(envelope)))
        #expect(session.receive(framed) == [.groupEnvelope(envelope)])
    }

    @Test func rejectedSignatureDoesNotOpenTheSession() throws {
        let key = Curve25519.Signing.PrivateKey()
        let noise = Data(repeating: 3, count: 32)
        let fingerprint = LANFrameCodec.fingerprint(forNoisePublicKey: noise)
        let member = LANMemberKey(fingerprint: fingerprint, signingPublicKey: key.publicKey.rawRepresentation)
        let local = LANLocalIdentity(noisePublicKey: noise, signingPublicKey: key.publicKey.rawRepresentation) { _ in nil }
        let session = LANSession(local: local, members: [member], makeChallenge: { Data(repeating: 1, count: 32) })
        let hello = try #require(LANFrameCodec.encode(.hello(noisePublicKey: noise, signingPublicKey: key.publicKey.rawRepresentation)))
        _ = session.receive(hello)
        let forged = try #require(LANFrameCodec.encode(.signature(Data(repeating: 2, count: 64))))
        #expect(session.receive(forged) == [.failed])
        #expect(!session.isAuthenticated)
    }

    @Test func streamDecoderSplitsLengthPrefixedFrames() throws {
        let first = try #require(LANFrameCodec.encode(.challenge(Data(repeating: 4, count: 32))))
        let second = try #require(LANFrameCodec.encode(.challenge(Data(repeating: 5, count: 32))))
        var decoder = LANStreamDecoder()
        let split = first.count / 2
        #expect(decoder.append(first.prefix(split)).isEmpty)
        let done = decoder.append(first.suffix(from: split) + second)
        #expect(done.count == 2)
        #expect(LANFrameCodec.decode(done[0]) == .challenge(Data(repeating: 4, count: 32)))
    }
}
