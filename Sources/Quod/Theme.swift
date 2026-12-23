import AppKit
import SwiftUI

/// Colours that stay readable as text on both light and dark windows, which the system's orange and green do not.
enum Theme {
    static let red = adaptive(light: 0xB3261E, dark: 0xFF8A80)
    static let amber = adaptive(light: 0x8A5300, dark: 0xF5C063)
    static let green = adaptive(light: 0x1B6E3C, dark: 0x72D391)
    static let teal = adaptive(light: 0x0F6470, dark: 0x6FD0D9)
    static let blue = adaptive(light: 0x2457C5, dark: 0x7AA7FF)
    static let card = Color.primary.opacity(0.035)
    static let line = Color.primary.opacity(0.10)

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// The strip under the title bar that says how things stand. It stays put while the rest scrolls.
struct StatusBanner<Lead: View, Trailing: View>: View {
    let tint: Color
    let title: String
    var subtitle: String = ""
    var titleColor: Color = .primary
    @ViewBuilder var lead: () -> Lead
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                lead().frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 18, weight: .bold)).foregroundStyle(titleColor).accessibilityAddTraits(.isHeader)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(subtitle)
                    }
                }
                Spacer(minLength: 0)
                trailing()
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(tint.opacity(0.10))
            Divider()
        }
    }
}

struct BannerSymbol: View {
    let name: String
    let color: Color

    var body: some View {
        Image(systemName: name).font(.system(size: 25)).foregroundStyle(color).accessibilityHidden(true)
    }
}

/// A rounded box that holds one group of things.
struct Card<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
    }
}

/// A small heading, what can be done with what it heads, and that below.
struct TitledSection<Accessory: View, Content: View>: View {
    let title: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                Spacer()
                accessory().controlSize(.small)
            }
            .padding(.horizontal, 2)
            content()
        }
    }
}

extension TitledSection where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, accessory: { EmptyView() }, content: content)
    }
}

/// A card that shows only its name until it is opened.
struct FoldingCard<Content: View>: View {
    let title: String
    @Binding var isOpen: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        Card {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(title).fontWeight(.medium)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                Divider()
                VStack(alignment: .leading, spacing: 8) { content() }.padding(12)
            }
        }
    }
}

/// The look of the icon buttons in a window's title bar.
struct TitleBarIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name).font(.system(size: 13)).frame(width: 26, height: 22).contentShape(.rect)
    }
}
