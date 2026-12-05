import SwiftUI

extension AppInfoView {
    // MARK: - Info pane

    @ViewBuilder
    var infoContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Branded Header
            VStack(alignment: .center, spacing: 6) {
                Text(Strings.appName)
                    .bitchatFont(size: 30, weight: .bold)
                    .foregroundColor(textColor)

                Text(Strings.tagline)
                    .bitchatFont(size: 14)
                    .foregroundColor(secondaryTextColor)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)

            // Quick Guide (matches the 4 root tabs in plain language)
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(verbatim: String(localized: "app_info.quick_guide.title", defaultValue: "QUICK GUIDE", comment: "Section header for friendly quick guide in Info tab"))

                settingsCard {
                    infoGuideRow(
                        icon: "bubble.left.and.bubble.right.fill",
                        tint: palette.accent,
                        title: String(localized: "onboarding.feature.chats.title", defaultValue: "Your family", comment: "Quick guide title for the family chat"),
                        detail: String(localized: "app_info.quick_guide.chats", defaultValue: "The family chat, plus private messages. Encrypted over the internet and over Bluetooth when you are together.", comment: "Quick guide description for family chats")
                    )

                    Divider().opacity(0.35)

                    infoGuideRow(
                        icon: "antenna.radiowaves.left.and.right",
                        tint: palette.accentBlue,
                        title: String(localized: "onboarding.feature.nearby.title", defaultValue: "Near or far", comment: "Quick guide title for transports"),
                        detail: String(localized: "app_info.quick_guide.nearby", defaultValue: "Bluetooth when you are nearby. Public relays when you are not. Public rooms stay hidden until you turn on classic rooms in Settings.", comment: "Quick guide description for transports and hidden public rooms")
                    )

                    Divider().opacity(0.35)

                    infoGuideRow(
                        icon: "globe.americas.fill",
                        tint: .purple,
                        title: String(localized: "onboarding.feature.places.title", defaultValue: "History on each phone", comment: "Quick guide title for the on-device archive"),
                        detail: String(localized: "app_info.quick_guide.places", defaultValue: "Each phone keeps an encrypted archive of messages, photos, and documents, and fills gaps from any other family member.", comment: "Quick guide description for the on-device family archive")
                    )
                }
            }

            // Privacy & Security
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(Strings.Privacy.title)

                settingsCard {
                    FeatureRow(info: Strings.Features.encryption)
                    Divider().opacity(0.35)
                    FeatureRow(info: Strings.Privacy.noTracking)
                    Divider().opacity(0.35)
                    FeatureRow(info: Strings.Privacy.panic)
                }
            }

            // Compact Symbols Guide (scannable 2-column grid)
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(Strings.Legend.title)

                settingsCard {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), alignment: .leading),
                            GridItem(.flexible(), alignment: .leading)
                        ],
                        alignment: .leading,
                        spacing: 12
                    ) {
                        ForEach(Strings.Legend.items, id: \.icon) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(item.color ?? palette.accent)
                                    .frame(width: 20, alignment: .center)

                                Text(item.text)
                                    .bitchatFont(size: 11)
                                    .foregroundColor(secondaryTextColor)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .padding()
    }

    private func infoGuideRow(
        icon: String,
        tint: Color,
        title: String,
        detail: String
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .bitchatFont(size: 14, weight: .semibold)
                    .foregroundColor(textColor)
                Text(detail)
                    .bitchatFont(size: 12)
                    .foregroundColor(secondaryTextColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct AppInfoFeatureInfo {
    let icon: String
    let title: Text
    let description: Text

    /// Catalog-backed strings (existing keys).
    init(icon: String, title: StaticString, description: StaticString) {
        self.icon = icon
        self.title = Text(String(localized: title))
        self.description = Text(String(localized: description))
    }
}

struct SectionHeader: View {
    private let title: Text
    @ThemedPalette private var palette

    private var textColor: Color { palette.primary }

    init(_ title: String) {
        self.title = Text(title)
    }

    /// For pre-resolved strings (new keys with inline defaultValue).
    init(verbatim title: String) {
        self.title = Text(title)
    }

    var body: some View {
        title
            .bitchatFont(size: 16, weight: .bold)
            .foregroundColor(textColor)
            .padding(.top, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct FeatureRow: View {
    let info: AppInfoFeatureInfo
    @ThemedPalette private var palette

    private var textColor: Color { palette.primary }

    private var secondaryTextColor: Color { palette.secondary }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: info.icon)
                .font(.bitchatSystem(size: 20))
                .foregroundColor(textColor)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 4) {
                info.title
                    .bitchatFont(size: 14, weight: .semibold)
                    .foregroundColor(textColor)

                info.description
                    .bitchatFont(size: 12)
                    .foregroundColor(secondaryTextColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
    }
}

#Preview("Default") {
    AppInfoView()
        .environment(LocationChannelsModel())
}

#Preview("Dynamic Type XXL") {
    AppInfoView()
        .environment(LocationChannelsModel())
        .environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge)
}

#Preview("Dynamic Type XS") {
    AppInfoView()
        .environment(LocationChannelsModel())
        .environment(\.sizeCategory, .extraSmall)
}
