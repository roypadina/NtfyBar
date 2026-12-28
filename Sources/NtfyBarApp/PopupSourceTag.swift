import AppKit
import PadinaDesignSystem
import SwiftUI

/// Names the app on every pop-up (the Padina apps' pop-ups look alike): its icon and name, top left.
struct PopupSourceTag: View {
    static let name = "NtfyBar"
    @Environment(\.pdTheme) private var theme

    var body: some View {
        HStack(spacing: 5) {
            Image(nsImage: PDApp.icon ?? NSApp.applicationIconImage).resizable().interpolation(.high)
                .frame(width: 15, height: 15)
                .accessibilityHidden(true)
            Text(Self.name).font(PDType.small.weight(.semibold)).foregroundStyle(theme.secondaryInk).fixedSize()
            // Between the tag and the row's first item.
            Text("·").font(PDType.title).foregroundStyle(theme.secondaryInk).fixedSize().accessibilityHidden(true)
        }
    }
}
