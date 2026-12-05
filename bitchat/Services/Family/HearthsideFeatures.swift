//
// HearthsideFeatures.swift
// bitchat
//
// Hearthside presents a family app on top of bitchat. Public mesh rooms,
// location channels, and the Cashu wallet stay in the tree so upstream merges
// stay possible, and this flag hides them from the main interface.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import Foundation

enum HearthsideFeatures {
    /// Off by default. Turn on to show Nearby, Places, and the wallet.
    static let classicFeaturesKey = "hearthside.showClassicBitchatFeatures"

    static func showClassicFeatures(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: classicFeaturesKey)
    }

    static func setShowClassicFeatures(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: classicFeaturesKey)
    }
}
