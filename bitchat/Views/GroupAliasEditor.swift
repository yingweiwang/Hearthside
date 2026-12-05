//
// GroupAliasEditor.swift
// bitchat
//
// A name shared with one group, and a private name that never leaves this device.
// The private name wins in the UI. The shared name and fingerprint stay visible
// so a renamed member can still be checked.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import HearthsideArchive
import SwiftUI

struct GroupMemberNameLabel: View {
    let member: GroupMember
    let groupID: Data

    @ObservedObject private var aliases = GroupAliasStore.shared
    @ThemedPalette private var palette

    var body: some View {
        let resolved = aliases.resolution(
            fingerprint: member.fingerprint,
            groupID: groupID,
            globalNickname: member.nickname
        )
        VStack(alignment: .leading, spacing: 2) {
            Text(resolved.displayName)
                .bitchatFont(size: 15)
                .foregroundColor(palette.primary)
            if resolved.showsPrivateOverride {
                Text(trustHint(resolved))
                    .bitchatFont(size: 11)
                    .foregroundColor(palette.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func trustHint(_ resolved: AliasResolution) -> String {
        String(
            format: String(
                localized: "hearthside.alias.trust_hint",
                defaultValue: "Shared as %@ · %@",
                comment: "Shows the name the group shares and a fingerprint prefix when a private alias is hiding it"
            ),
            resolved.sharedName,
            AliasResolver.shortFingerprint(resolved.fingerprint)
        )
    }
}

struct GroupMemberAliasButton: View {
    let member: GroupMember
    let groupID: Data
    let groupPeerID: PeerID
    let isSelf: Bool

    @Environment(PrivateConversationModel.self) private var privateConversationModel
    @ThemedPalette private var palette
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Text(String(localized: "hearthside.alias.edit", defaultValue: "Name", comment: "Button that opens the group name editor for a member"))
                .bitchatFont(size: 11, weight: .semibold)
                .foregroundColor(palette.accent)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isPresented) {
            GroupAliasEditorSheet(
                member: member,
                groupID: groupID,
                groupPeerID: groupPeerID,
                isSelf: isSelf
            )
            .environment(privateConversationModel)
        }
    }
}

private struct GroupAliasEditorSheet: View {
    let member: GroupMember
    let groupID: Data
    let groupPeerID: PeerID
    let isSelf: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(PrivateConversationModel.self) private var privateConversationModel
    @ObservedObject private var aliases = GroupAliasStore.shared
    @ThemedPalette private var palette
    @State private var sharedName = ""
    @State private var privateName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ThemedSheetHeader(
                title: String(localized: "hearthside.alias.edit", defaultValue: "Name", comment: "Title of the name editor"),
                trailing: {
                    Button(String(localized: "hearthside.alias.save", defaultValue: "Save", comment: "Saves a group name or a private alias")) {
                        save()
                    }
                    .buttonStyle(.plain)
                },
                onClose: { dismiss() }
            )
            VStack(alignment: .leading, spacing: 12) {
                if isSelf {
                    Text(String(localized: "hearthside.alias.name_in_group", defaultValue: "Name in this group", comment: "Field for the name other members of this group will see"))
                        .bitchatFont(size: 12, weight: .semibold)
                        .foregroundColor(palette.secondary)
                    TextField(member.nickname, text: $sharedName)
                        .textFieldStyle(.plain)
                        .bitchatFont(size: 16)
                }
                Text(String(localized: "hearthside.alias.private_name", defaultValue: "Private name on this device", comment: "Field for a local-only alias that is never sent"))
                    .bitchatFont(size: 12, weight: .semibold)
                    .foregroundColor(palette.secondary)
                TextField(member.nickname, text: $privateName)
                    .textFieldStyle(.plain)
                    .bitchatFont(size: 16)
                Text(verbatim: member.fingerprint)
                    .bitchatFont(size: 11)
                    .foregroundColor(palette.secondary)
                    .textSelection(.enabled)
                Button(String(localized: "hearthside.alias.clear", defaultValue: "Clear private name", comment: "Removes the local-only alias for this person")) {
                    privateName = ""
                    privateConversationModel.setPrivateAlias(nil, fingerprint: member.fingerprint)
                    dismiss()
                }
                .buttonStyle(.plain)
                .foregroundColor(palette.accent)
            }
            .padding(.horizontal, 16)
            Spacer()
        }
        .themedSheetBackground()
        .onAppear {
            sharedName = aliases.sharedName(groupID: groupID, fingerprint: member.fingerprint) ?? member.nickname
            privateName = aliases.privateAlias(for: member.fingerprint) ?? ""
        }
    }

    private func save() {
        if isSelf {
            privateConversationModel.publishMyGroupName(sharedName, groupPeerID: groupPeerID)
        }
        privateConversationModel.setPrivateAlias(privateName, fingerprint: member.fingerprint)
        dismiss()
    }
}
