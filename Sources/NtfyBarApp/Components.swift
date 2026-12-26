import PadinaDesignSystem
import SwiftUI

/// Master list for the Topics, Servers and Rules tabs (MaccyPlus ActionsSettingsPane sidebar):
/// list, divider, borderless +/− footer, 220 pt wide.
struct SidebarPane<Rows: View, Extra: View>: View {
    @Binding var selection: UUID?
    var onAdd: () -> Void
    var onRemove: () -> Void
    var removeDisabled = false
    var removeHelp = ""
    @ViewBuilder var rows: () -> Rows
    @ViewBuilder var extraButtons: () -> Extra

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) { rows() }
                .listStyle(.plain).contentMargins(.vertical, 6, for: .scrollContent)
            Divider()
            HStack(spacing: 4) {
                Button(action: onAdd) { Image(systemName: "plus") }.help("Add").accessibilityLabel("Add")
                Button(action: onRemove) { Image(systemName: "minus") }.disabled(removeDisabled)
                    .help(removeHelp.isEmpty ? "Remove" : removeHelp).accessibilityLabel("Remove")
                extraButtons()
                Spacer()
            }
            .buttonStyle(.borderless).padding(6)
        }
        .frame(width: 220)
    }
}

/// Sidebar row: its circle (grey and struck through while off), title, caption.
struct SidebarRow: View {
    var enabled = true
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        PDListRow(content, placeLines: 2)
    }

    private var content: PDRowContent {
        var row = PDRowContent(title, role: enabled ? .news : .quiet, kind: PDKind("State", icon: PDIcon(icon)))
        row.place = subtitle
        row.dimmed = !enabled
        row.stateSentence = enabled ? "Enabled" : "Disabled"
        row.spoken = [enabled ? "Enabled" : "Disabled", title, subtitle].joined(separator: ", ")
        return row
    }
}

/// Editor with a pinned footer bar, so Save stays visible however long the form is.
struct EditorPane<Content: View, Leading: View, Trailing: View>: View {
    @ViewBuilder var content: () -> Content
    @ViewBuilder var leading: () -> Leading     // status / test button
    @ViewBuilder var trailing: () -> Trailing   // error text + Save

    var body: some View {
        VStack(spacing: 0) {
            content().frame(maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) { leading(); Spacer(minLength: 0); trailing() }
                .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }
}

/// `PDEmpty` in the middle of an empty list or detail pane.
struct EmptyPane: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        PDEmpty(title, text: text, icon: PDIcon(icon), role: .news).padding(.horizontal).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Grouped-form section footer: small, grey, flush-left. SwiftPM links against the macOS 14 SDK,
/// where the form's default footer is trailing body text, so the newer-SDK look is pinned here.
struct FormFooter: View {
    let text: String
    var warning = false

    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }

    var body: some View {
        Text(text).font(PDType.small).foregroundStyle(warning ? Theme.look.tone(.fix).ink : Theme.look.secondaryInk)
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}
