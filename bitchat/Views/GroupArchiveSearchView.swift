//
// GroupArchiveSearchView.swift
// bitchat
//
// Search one group or every group this device belongs to. Results never
// include a group that was not passed in.
//
// This is free and unencumbered software released into the public domain.
// For more information, see <https://unlicense.org>
//

import BitFoundation
import HearthsideArchive
import SwiftUI

struct GroupArchiveSearchView: View {
    let groups: [BitchatGroup]
    let initialGroupID: Data?

    @Environment(\.dismiss) private var dismiss
    @ThemedPalette private var palette
    @State private var text = ""
    @State private var scopeAllGroups = false
    @State private var kind: ArchiveItemKind?
    @State private var sender = ""
    @State private var place = ""
    @State private var hits: [ArchiveSearchHit] = []
    @ObservedObject private var aliases = GroupAliasStore.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            filters
            results
        }
        .themedSheetBackground()
        .onAppear {
            scopeAllGroups = initialGroupID == nil
            refresh()
        }
    }

    private var header: some View {
        ThemedSheetHeader(
            title: String(localized: "hearthside.search.title", defaultValue: "Search", comment: "Title of the group archive search sheet"),
            trailing: {
                Button(String(localized: "common.done", defaultValue: "Done", comment: "Closes the archive search sheet")) {
                    dismiss()
                }
                .buttonStyle(.plain)
            },
            onClose: { dismiss() }
        )
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(
                String(localized: "hearthside.search.placeholder", defaultValue: "Photos, documents, or chat", comment: "Placeholder for archive search"),
                text: $text
            )
            .textFieldStyle(.plain)
            .bitchatFont(size: 16)
            .onSubmit { refresh() }

            Picker(
                String(localized: "hearthside.search.scope.label", defaultValue: "Where", comment: "Accessibility label for choosing one group or all groups"),
                selection: $scopeAllGroups
            ) {
                Text(String(localized: "hearthside.search.scope.group", defaultValue: "This group", comment: "Search only the open group")).tag(false as Bool)
                Text(String(localized: "hearthside.search.scope.all", defaultValue: "All my groups", comment: "Search every group on this device")).tag(true as Bool)
            }
            .pickerStyle(.segmented)
            .onChange(of: scopeAllGroups) { _, _ in refresh() }

            kindChoices
            TextField(
                String(localized: "hearthside.search.sender", defaultValue: "Person", comment: "Filter archive search by sender name"),
                text: $sender
            )
            .textFieldStyle(.plain)
            .onSubmit { refresh() }
            TextField(
                String(localized: "hearthside.search.place", defaultValue: "Place or coordinates", comment: "Filter archive search by place text or GPS label"),
                text: $place
            )
            .textFieldStyle(.plain)
            .onSubmit { refresh() }
        }
        .padding(16)
    }

    private var kindChoices: some View {
        HStack(spacing: 8) {
            kindButton(nil, title: String(localized: "hearthside.search.kind.all", defaultValue: "All", comment: "Search every archive item type"))
            kindButton(ArchiveItemKind.photo, title: String(localized: "hearthside.search.kind.photo", defaultValue: "Photos", comment: "Search only photos"))
            kindButton(ArchiveItemKind.document, title: String(localized: "hearthside.search.kind.document", defaultValue: "Documents", comment: "Search only documents"))
            kindButton(ArchiveItemKind.chat, title: String(localized: "hearthside.search.kind.chat", defaultValue: "Chat", comment: "Search only chat messages"))
        }
    }

    private func kindButton(_ value: ArchiveItemKind?, title: String) -> some View {
        Button {
            kind = value
            refresh()
        } label: {
            Text(title)
                .bitchatFont(size: 12, weight: kind == value ? .semibold : .regular)
                .foregroundColor(kind == value ? palette.accent : palette.secondary)
        }
        .buttonStyle(.plain)
    }

    private var results: some View {
        Group {
            if hits.isEmpty {
                Text(String(localized: "hearthside.search.empty", defaultValue: "Nothing in this group matches yet.", comment: "Empty archive search results"))
                    .bitchatFont(size: 14)
                    .foregroundColor(palette.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if showsPhotoGrid {
                        photoGrid
                    }
                    ForEach(hits, id: \.stableID) { hit in
                        resultRow(hit)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var showsPhotoGrid: Bool {
        kind == nil || kind == ArchiveItemKind.photo
    }

    private var photoGrid: some View {
        let photos = hits.filter { $0.document.kind == .photo }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
            ForEach(photos, id: \.stableID) { hit in
                Text(hit.document.caption.isEmpty ? hit.document.tags.joined(separator: ", ") : hit.document.caption)
                    .bitchatFont(size: 11)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
                    .padding(8)
                    .background(palette.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.vertical, 8)
    }

    private func resultRow(_ hit: ArchiveSearchHit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(displayedSender(hit.document).name)
                .bitchatFont(size: 13, weight: .semibold)
                .foregroundColor(palette.primary)
            if let hint = displayedSender(hit.document).hint {
                Text(hint)
                    .bitchatFont(size: 11)
                    .foregroundColor(palette.secondary)
                    .lineLimit(1)
            }
            Text(rowDetail(hit.document))
                .bitchatFont(size: 13)
                .foregroundColor(palette.secondary)
                .lineLimit(3)
        }
        .padding(.vertical, 4)
    }

    private func rowDetail(_ document: ArchiveSearchDocument) -> String {
        let pieces = [document.caption, document.recognizedText, document.tags.joined(separator: ", "), document.place]
        return pieces
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func refresh() {
        _ = aliases.revision
        let ids = scopedGroupIDs
        let found = GroupArchiveIndexer.search(ArchiveSearchQuery(
            text: text,
            groupIDs: ids,
            kind: kind,
            sender: nil,
            place: place.isEmpty ? nil : place
        ))
        let filter = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty else {
            hits = found
            return
        }
        hits = found.filter { senderMatches($0.document, filter: filter) }
    }

    private func displayedSender(_ document: ArchiveSearchDocument) -> (name: String, hint: String?) {
        guard let group = groups.first(where: { $0.groupID == document.groupID }),
              let member = member(matching: document.sender, in: group) else {
            let name = document.sender.isEmpty ? document.kind.rawValue : document.sender
            return (name, nil)
        }
        let resolved = aliases.resolution(
            fingerprint: member.fingerprint,
            groupID: group.groupID,
            globalNickname: member.nickname
        )
        let hint = resolved.showsPrivateOverride
            ? "\(resolved.sharedName) · \(AliasResolver.shortFingerprint(resolved.fingerprint))"
            : nil
        return (resolved.displayName, hint)
    }

    private func senderMatches(_ document: ArchiveSearchDocument, filter: String) -> Bool {
        if document.sender.range(of: filter, options: .caseInsensitive) != nil { return true }
        guard let group = groups.first(where: { $0.groupID == document.groupID }),
              let member = member(matching: document.sender, in: group) else { return false }
        let resolved = aliases.resolution(
            fingerprint: member.fingerprint,
            groupID: group.groupID,
            globalNickname: member.nickname
        )
        if resolved.displayName.range(of: filter, options: .caseInsensitive) != nil { return true }
        if resolved.sharedName.range(of: filter, options: .caseInsensitive) != nil { return true }
        return resolved.fingerprint.lowercased().hasPrefix(filter.lowercased())
    }

    private func member(matching storedSender: String, in group: BitchatGroup) -> GroupMember? {
        group.members.first { member in
            member.nickname.caseInsensitiveCompare(storedSender) == .orderedSame
                || aliases.sharedName(groupID: group.groupID, fingerprint: member.fingerprint)?
                    .caseInsensitiveCompare(storedSender) == .orderedSame
        }
    }

    private var scopedGroupIDs: [Data] {
        if scopeAllGroups {
            return groups.map(\.groupID)
        }
        if let initialGroupID, groups.contains(where: { $0.groupID == initialGroupID }) {
            return [initialGroupID]
        }
        return groups.map(\.groupID)
    }
}
