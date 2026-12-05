//
// GroupAliasStore.swift
// bitchat
//
// Shared names travel inside the group-encrypted channel and are cached here.
// Private names never leave the device. Both maps are sealed with
// ChaCha20-Poly1305 under a Keychain key. Panic wipe and Stealth Mode delete them.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import CryptoKit
import Foundation
import HearthsideArchive

@MainActor
final class GroupAliasStore: ObservableObject {
    static let shared = GroupAliasStore()

    @Published private(set) var revision = 0

    private var sharedNames: [String: String] = [:]
    private var privateNames: [String: String] = [:]
    private var key: SymmetricKey
    private let fileURL: URL?

    private init() {
        let keychain = KeychainManager.makeDefault()
        if let existing = keychain.getIdentityKey(forKey: Self.keyAccount), existing.count == 32 {
            key = SymmetricKey(data: existing)
        } else {
            key = SymmetricKey(size: .bits256)
            let raw = key.withUnsafeBytes { Data($0) }
            _ = keychain.saveIdentityKey(raw, forKey: Self.keyAccount)
        }
        fileURL = Self.makeURL()
        load()
    }

    func resolution(fingerprint: String, groupID: Data, globalNickname: String) -> AliasResolution {
        _ = revision
        return AliasResolver.resolve(
            fingerprint: fingerprint,
            globalNickname: globalNickname,
            sharedGroupName: sharedNames[Self.sharedKey(groupID, fingerprint)],
            privateAlias: privateNames[fingerprint.lowercased()]
        )
    }

    func displayName(fallback: String, fingerprintPrefix: String?, groupID: Data?) -> String {
        guard let fingerprintPrefix, !fingerprintPrefix.isEmpty,
              let fingerprint = fingerprint(matching: fingerprintPrefix, groupID: groupID),
              let groupID else { return fallback }
        let resolved = resolution(fingerprint: fingerprint, groupID: groupID, globalNickname: fallback)
        return resolved.displayName
    }

    func setSharedName(_ name: String, groupID: Data, fingerprint: String) {
        guard let cleaned = AliasResolver.cleaned(name) else { return }
        sharedNames[Self.sharedKey(groupID, fingerprint)] = cleaned
        revision += 1
        save()
    }

    func setPrivateAlias(_ name: String?, fingerprint: String) {
        let key = fingerprint.lowercased()
        if let cleaned = AliasResolver.cleaned(name) {
            privateNames[key] = cleaned
        } else {
            privateNames.removeValue(forKey: key)
        }
        revision += 1
        save()
    }

    func privateAlias(for fingerprint: String) -> String? {
        privateNames[fingerprint.lowercased()]
    }

    func sharedName(groupID: Data, fingerprint: String) -> String? {
        sharedNames[Self.sharedKey(groupID, fingerprint)]
    }

    func wipe() {
        sharedNames.removeAll()
        privateNames.removeAll()
        revision += 1
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        let keychain = KeychainManager.makeDefault()
        _ = keychain.deleteIdentityKey(forKey: Self.keyAccount)
        key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        _ = keychain.saveIdentityKey(raw, forKey: Self.keyAccount)
    }

    private func fingerprint(matching prefix: String, groupID: Data?) -> String? {
        if let direct = privateNames.keys.first(where: { $0.hasPrefix(prefix.lowercased()) }) {
            return direct
        }
        guard let groupID else { return nil }
        let groupPrefix = groupID.hexLowercased() + "|"
        return sharedNames.keys.first { key in
            key.hasPrefix(groupPrefix) && String(key.dropFirst(groupPrefix.count)).hasPrefix(prefix.lowercased())
        }.map { String($0.dropFirst(groupPrefix.count)) }
    }

    private static func sharedKey(_ groupID: Data, _ fingerprint: String) -> String {
        groupID.hexLowercased() + "|" + fingerprint.lowercased()
    }

    private struct Snapshot: Codable {
        var shared: [String: String]
        var privateAliases: [String: String]
    }

    private func load() {
        guard let fileURL, let combined = try? Data(contentsOf: fileURL),
              let box = try? ChaChaPoly.SealedBox(combined: combined),
              let plaintext = try? ChaChaPoly.open(box, using: key),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: plaintext) else { return }
        sharedNames = snapshot.shared
        privateNames = snapshot.privateAliases
    }

    private func save() {
        guard let fileURL else { return }
        let snapshot = Snapshot(shared: sharedNames, privateAliases: privateNames)
        guard let plaintext = try? JSONEncoder().encode(snapshot),
              let box = try? ChaChaPoly.seal(plaintext, using: key) else { return }
        let combined = box.combined
        try? combined.write(to: fileURL, options: writingOptions)
    }

    private var writingOptions: Data.WritingOptions {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        return options
    }

    private static let keyAccount = "hearthside.groupAliasKey"

    private static func makeURL() -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        let directory = base.appendingPathComponent("hearthside-family-archive", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("aliases.sealed")
    }
}
