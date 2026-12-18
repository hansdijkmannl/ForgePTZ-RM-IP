import AppKit
import SwiftUI

/// Where people can support ForgePTZ RM-IP: free software, gifts welcome.
enum Support {
    static let readme = URL(string: "https://github.com/hansdijkmannl/ForgePTZ-RM-IP#readme")!
    static let buyMeACoffee = URL(string: "https://buymeacoffee.com/hansdijkmannl")!

    static func open(_ url: URL) { NSWorkspace.shared.open(url) }
}

/// Menu items for the Help menu and the header's Support button.
struct SupportLinks: View {
    var body: some View {
        Button("Buy Me a Coffee…") { Support.open(Support.buyMeACoffee) }
    }
}

/// Small heart button in the header, styled as a tile.
struct SupportButton: View {
    var body: some View {
        Menu {
            Text("ForgePTZ RM-IP is free. A gift keeps it going.")
            Divider()
            SupportLinks()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "heart.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.accent)
                Text("Support").font(Theme.labelFont(10.5)).textCase(.uppercase).tracking(0.5)
                    .foregroundStyle(Theme.value)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Theme.tile, in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.border))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Support ForgePTZ RM-IP")
    }
}
