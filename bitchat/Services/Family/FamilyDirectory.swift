//
// FamilyDirectory.swift
// bitchat
//
// Remembers which bitchat groups belong to this device, in list order.
// A legacy single "primary family" id is migrated to the first group.
// It does not change the group wire format or move archive bytes between groups.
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

    /// Older builds stored one "primary family" and opened it at launch.
    /// That id becomes the first group in the list. Archive files are already
    /// keyed by group id, so they stay with that group and are not copied
    /// into any other group.
    static func migrateSingleFamilyIntoGroupList(in defaults: UserDefaults = .standard) {
        guard let primary = primaryGroupID(in: defaults) else { return }
        let hex = primary.hexEncodedString()
        var ids = defaults.stringArray(forKey: idsKey) ?? []
        if let index = ids.firstIndex(of: hex) {
            if index != 0 {
                ids.remove(at: index)
                ids.insert(hex, at: 0)
                defaults.set(ids, forKey: idsKey)
            }
        } else {
            ids.insert(hex, at: 0)
            defaults.set(ids, forKey: idsKey)
        }
    }

    static func orderedGroupIDs(in defaults: UserDefaults = .standard) -> [Data] {
        migrateSingleFamilyIntoGroupList(in: defaults)
        return (defaults.stringArray(forKey: idsKey) ?? []).compactMap { hex in
            guard let data = Data(hexString: hex), data.count == BitchatGroup.groupIDLength else { return nil }
            return data
        }
    }

    static func reset(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: idsKey)
        defaults.removeObject(forKey: primaryKey)
    }
}
