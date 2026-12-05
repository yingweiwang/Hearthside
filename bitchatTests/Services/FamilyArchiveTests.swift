//
// FamilyArchiveTests.swift
// bitchatTests
//
// App-level checks. The archive, reconciler, and sync codec are tested in
// localPackages/HearthsideArchive, which builds without the Apple Network
// framework the Tor package needs.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import Foundation
import Testing
@testable import bitchat

struct HearthsideAppFamilyTests {
    @Test func directoryRemembersTheFirstFamilyAndResetClearsIt() {
        let suite = "hearthside-family-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let first = Data(repeating: 0x01, count: 16)
        let second = Data(repeating: 0x02, count: 16)
        FamilyDirectory.register(groupID: first, defaults: defaults)
        FamilyDirectory.register(groupID: second, defaults: defaults)
        #expect(FamilyDirectory.primaryGroupID(in: defaults) == first)
        FamilyDirectory.reset(in: defaults)
        #expect(FamilyDirectory.primaryGroupID(in: defaults) == nil)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func legacyPrimaryBecomesTheFirstGroup() {
        let suite = "hearthside-migrate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let first = Data(repeating: 0x11, count: 16)
        let second = Data(repeating: 0x22, count: 16)
        FamilyDirectory.register(groupID: first, defaults: defaults)
        FamilyDirectory.register(groupID: second, defaults: defaults)
        defaults.set([second.hexEncodedString(), first.hexEncodedString()], forKey: FamilyDirectory.idsKey)
        let ordered = FamilyDirectory.orderedGroupIDs(in: defaults)
        #expect(ordered.first == first)
        #expect(ordered.contains(second))
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func classicRoomsStayOffUntilAsked() {
        let suite = "hearthside-features-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        #expect(HearthsideFeatures.showClassicFeatures(in: defaults) == false)
        HearthsideFeatures.setShowClassicFeatures(true, in: defaults)
        #expect(HearthsideFeatures.showClassicFeatures(in: defaults))
        defaults.removePersistentDomain(forName: suite)
    }
}
