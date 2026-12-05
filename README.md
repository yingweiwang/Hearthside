# Hearthside

Hearthside is a private sharing app built around groups: a household, parents and siblings, just brothers, or a group of one. A person belongs to many groups. Chats, photos, and documents stay inside the group they were shared with.

It is a fork of [bitchat](https://github.com/permissionlesstech/bitchat) (public domain, Swift, iOS and macOS). The transport design is unchanged:

- Bluetooth LE mesh when people are nearby
- Nostr relays when they are apart
- Blossom servers for encrypted media
- store-and-forward
- end-to-end encryption

Public relays and Blossom servers are acceptable because they only see ciphertext. Hearthside does not add a server, a home peer, or an always-on family device for the person running it.

## What changed in this fork

- The iOS and macOS app presents itself as **Hearthside**. Internal Swift module and type names (`bitchat`, `BitchatGroup`, `GroupProtocol`, and the rest) are intentionally unchanged so later merges from upstream stay possible.
- A **group** is a bitchat private group. The home screen is the group list: create a group (including a group of one), join with a link or QR code, and switch between groups. Each group has its own keys and its own archive. Inviting someone into a one-person group later lets them catch up through reconciliation. The roster wire format still caps a group at 64 people.
- Common actions are buttons. Slash commands still work, but you do not need them to create a group, invite someone, or send a message.
- **Nearby**, **Places**, and the Cashu wallet are hidden until Settings → **Show classic rooms**. The code is still there.
- **On-device archive.** Every phone keeps an encrypted copy of each group's messages, photos, and documents. Archives are partitioned by group id and are never offered to another group. When two members of the same group connect, they compare message IDs and hashes and exchange gaps. Panic wipe and Stealth Mode delete every archive, the search index, and aliases.
- **Names.** Each person can share a different display name in each group. That name travels in the group-encrypted channel, so everyone in the group sees it. A private name (for example "Grandma") stays on this device only, encrypted at rest, and overrides the shared name in chat, the member list, and search. The shared name and fingerprint stay visible so a rename cannot impersonate someone unnoticed.
- **Same Wi-Fi.** Members on one local network discover each other with Bonjour (`_hearthside._tcp`) and connect over TCP, including peer-to-peer Wi-Fi. The advert is a fingerprint prefix with an empty TXT record. A peer is accepted only after they sign a challenge with the signing key already pinned in a group roster. Group traffic still uses the group key. When every other member is on that link, messages stay off internet relays. Documents up to 32 MB can move directly between those peers. Photos are still compressed before they are sent.
- **Search.** SQLite FTS5 plus on-device Vision (tags, OCR, faces, image feature prints) and EXIF. Search one group or every group on the phone. MobileCLIP is not bundled: its weights are licensed for research only, not for a product. `ArchiveTextEmbedding` is the hook for a permissively licensed Core ML encoder later. Until then, ranking uses a local token embedding over captions, tags, OCR, and chat.

Group photos use the existing encrypted Blossom path when someone is not on the same Wi-Fi. Documents up to 1 MB use that same path. On a shared Wi-Fi network, documents up to 32 MB go directly to the members who are there. The archive stores the decrypted bytes after they have been on the device. A large file for someone who is not on the local network still needs an internet upload. Once any member has the bytes, later catch-up can move them. A one-person group never needs a peer, and it keeps the 1 MB document cap.

## Upstream

bitchat is public domain. See [LICENSE](LICENSE). This fork keeps that dedication.

The protocol, whitepaper, and threat model below the product name are bitchat's. Hearthside does not operate the relay list or the push gateway. Background push stays optional and off by default. It still expects someone else's gateway if you turn it on. Leave it off if you want no service of your own and no dependency on a push gateway.

## Build and run on an iPhone

The iOS app has been built with Xcode 27.2 (scheme **bitchat (iOS)**, iPhone 17 Pro simulator). The steps below are for that Xcode.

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

That suite was run here (Swift 6.2.3 on Linux): alias resolution, the LAN frame codec and handshake, archive exchange, and search ranking. The iOS app itself is not built on this machine.

The full app `swift test` at the repository root needs a Mac. The Tor package imports Apple's Network framework, which this Linux environment does not have, and there is no Xcode here, so the iOS app itself was not compiled or launched. An unsigned Mac build, when Xcode is available:

```bash
xcodebuild -project bitchat.xcodeproj -scheme "bitchat (macOS)" \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

## Layout note

User-facing English copy was updated for the family app. Other languages still carry upstream wording except where the product name itself was replaced. New Hearthside-only strings are English in every locale until a translation pass.

Internal module names were not renamed. A future merge from bitchat should mostly be a normal merge of `bitchat/` rather than a rename across the tree.
