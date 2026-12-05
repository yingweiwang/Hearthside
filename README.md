# Hearthside

Hearthside is a private sharing app for families: chats, photos, and documents that stay inside one family, with many families able to use the app independently of each other.

It is a fork of [bitchat](https://github.com/permissionlesstech/bitchat) (public domain, Swift, iOS and macOS). The transport design is unchanged:

- Bluetooth LE mesh when people are nearby
- Nostr relays when they are apart
- Blossom servers for encrypted media
- store-and-forward
- end-to-end encryption

Public relays and Blossom servers are acceptable because they only see ciphertext. Hearthside does not add a server, a home peer, or an always-on family device for the person running it.

## What changed in this fork

- The iOS and macOS app presents itself as **Hearthside**. Internal Swift module and type names (`bitchat`, `BitchatGroup`, `GroupProtocol`, and the rest) are intentionally unchanged so later merges from upstream stay possible.
- A **family** is a bitchat private group. You create one from the Chats tab, invite people with the existing link or QR flow, and the app opens that chat when nothing else is selected.
- Common actions are buttons. Slash commands still work, but you do not need them to create a family, invite someone, or send a message.
- **Nearby**, **Places**, and the Cashu wallet are hidden until Settings → **Show classic rooms**. The code is still there.
- **On-device archive.** Every phone keeps an encrypted copy of the family messages, photos, and documents it has seen. The key is in the Keychain. When two members connect over the mesh or through relays, they compare message IDs and hashes and exchange what the other is missing, including file bytes, so history does not depend on a relay keeping old events. Panic wipe and Stealth Mode delete the archive.

Group photos use the existing encrypted Blossom path (the composer now allows them). Documents (PDF, text, and other files up to 1 MB) use that same path. The archive stores the decrypted bytes after they have been on the device. A family that has never had internet still cannot upload the first copy of a large file, because group messages are not a Bluetooth file transfer. Once any member has the bytes, later catch-up can move them without the server.

## Upstream

bitchat is public domain. See [LICENSE](LICENSE). This fork keeps that dedication.

The protocol, whitepaper, and threat model below the product name are bitchat's. Hearthside does not operate the relay list or the push gateway. Background push stays optional and off by default. It still expects someone else's gateway if you turn it on. Leave it off if you want no service of your own and no dependency on a push gateway.

## Build and run on an iPhone

This repository was not built with Xcode in the environment that prepared the change. Use a Mac with Xcode 16 or newer (iOS 17 SDK).

1. Install Xcode and open the project:

   ```bash
   git clone <your hearthside repo>
   cd hearthside
   open bitchat.xcodeproj
   ```

   The Xcode project and the Swift module are still named `bitchat` on purpose.

2. Create a local signing config and put your Apple Developer Team ID in it (the 10-character id from [developer.apple.com/account](https://developer.apple.com/account) → Membership):

   ```bash
   cp Configs/Local.xcconfig.example Configs/Local.xcconfig
   ```

   Edit `Configs/Local.xcconfig`:

   ```
   DEVELOPMENT_TEAM = YOURTEAMID
   PRODUCT_BUNDLE_IDENTIFIER = app.hearthside.YOURTEAMID
   APP_GROUP_ID = group.app.hearthside.YOURTEAMID
   PUSH_KEYCHAIN_GROUP = app.hearthside.YOURTEAMID.push
   ```

   `YOURTEAMID` must match `DEVELOPMENT_TEAM`. Register that bundle id, the app group, and the keychain group for your team. Tracked entitlement files already use `$(APP_GROUP_ID)` and `$(PUSH_KEYCHAIN_GROUP)`.

3. In Xcode, select the scheme **bitchat (iOS)**, choose your iPhone as the run destination, and press Run. The home screen name is Hearthside. The first launch asks you to pick a nickname. Then use **Create a family** and **Invite someone**.

4. Trust the developer certificate on the phone if iOS blocks the first install (Settings → General → VPN & Device Management).

A signed Release build uses the same local config, because `Configs/Release.xcconfig` optionally includes `Local.xcconfig`. The committed bundle id `app.hearthside` is only a placeholder.

### Checks that do not need a device

The archive, the gap check, and the catch-up exchange are a small library so they can be tested without Xcode or the Tor stack:

```bash
cd localPackages/HearthsideArchive
swift test
```

That suite was run here (Swift 6.2.3 on Linux): 8 tests, all passed, including two archives exchanging a text message and a file until their manifests match, sealed storage that does not contain the plaintext, and panic-style wipe.

The full app `swift test` at the repository root needs a Mac. The Tor package imports Apple's Network framework, which this Linux environment does not have, and there is no Xcode here, so the iOS app itself was not compiled or launched. An unsigned Mac build, when Xcode is available:

```bash
xcodebuild -project bitchat.xcodeproj -scheme "bitchat (macOS)" \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

## Layout note

User-facing English copy was updated for the family app. Other languages still carry upstream wording except where the product name itself was replaced. New Hearthside-only strings are English in every locale until a translation pass.

Internal module names were not renamed. A future merge from bitchat should mostly be a normal merge of `bitchat/` rather than a rename across the tree.
