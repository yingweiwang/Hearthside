//
// FamilyDirectory.swift
// bitchat
//
// A family is a bitchat private group (GroupProtocol). This directory only
// remembers which group the app should open on launch. It does not change
// the group wire format.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import Foundation

enum FamilyDirectory {
    static let idsKey = "hearthside.familyGroupIDHexes"
    static let primaryKey = "hearthside.primaryFamilyGroupIDHex"

    static func register(groupID: Data, defaults: UserDefaults = .standard) {
        guard groupID.count == BitchatGroup.groupIDLength else { return }
        let hex = groupID.hexEncodedString()
        var ids = defaults.stringArray(forKey: idsKey) ?? []
        if !ids.contains(hex) {
            ids.append(hex)
            defaults.set(ids, forKey: idsKey)
        }
        if defaults.string(forKey: primaryKey) == nil {
            defaults.set(hex, forKey: primaryKey)
        }
    }

    static func primaryGroupID(in defaults: UserDefaults = .standard) -> Data? {
        guard let hex = defaults.string(forKey: primaryKey),
              let data = Data(hexString: hex),
              data.count == BitchatGroup.groupIDLength else {
            return nil
        }
        return data
    }

    /// Picks a launch family when the user already belongs to groups but has
    /// not created one since this directory existed.
    static func adoptPrimaryIfNeeded(groups: [BitchatGroup], defaults: UserDefaults = .standard) {
        if let primary = primaryGroupID(in: defaults),
           groups.contains(where: { $0.groupID == primary }) {
            return
        }
        guard let first = groups.first else { return }
        defaults.removeObject(forKey: primaryKey)
        register(groupID: first.groupID, defaults: defaults)
    }

    static func reset(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: idsKey)
        defaults.removeObject(forKey: primaryKey)
    }
}
