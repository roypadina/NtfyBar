import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// The list beside an editor (Topics, Servers and Rules): its rows, with + and − under them.
struct SidebarPane<Rows: View, Extra: View>: View {
    @Binding var selection: UUID?
    var onAdd: () -> Void
    var onRemove: () -> Void
    var removeDisabled = false
    var removeHelp: String?
    @ViewBuilder var rows: () -> Rows
    @ViewBuilder var extraButtons: () -> Extra

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) { rows() }
                .listStyle(.plain).scrollContentBackground(.hidden).contentMargins(.vertical, 5, for: .scrollContent)
            PDAddRemove(addTip: localized("Add"), removeTip: removeHelp ?? localized("Remove"), add: onAdd, remove: removeDisabled ? nil : onRemove, more: extraButtons)
        }
        .background(Theme.look.soft).clipShape(RoundedRectangle(cornerRadius: PDRadius.inner, style: .continuous))
        .frame(width: 200).padding(.leading, 20).padding(.top, 4).padding(.bottom, 18)
    }
}

/// A row of that list: its symbol (grey and struck through while off), title, and two lines about it.
struct SidebarRow: View {
    static let height: CGFloat = 54
    var enabled = true
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).frame(width: 16)
                .foregroundStyle(enabled ? Theme.look.accent : Theme.look.secondaryInk)
            SidebarWords(title: title, subtitle: subtitle, enabled: enabled)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([enabled ? localized("Enabled") : localized("Disabled"), title, subtitle].joined(separator: localized(", ")))
    }
}

struct SidebarWords: View {
    let title: String, subtitle: String, enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(PDType.font(13, .semibold)).foregroundStyle(enabled ? Theme.look.ink : Theme.look.secondaryInk).lineLimit(1)
            Text(subtitle).font(PDType.font(11)).foregroundStyle(Theme.look.secondaryInk).lineLimit(2)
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

/// Beside Save while a new item is open: throws it away without a question, as picking another item does with an unsaved edit.
struct CancelNew: View {
    let tip: String
    let action: () -> Void
    var body: some View { Button("Cancel", action: action).keyboardShortcut(.cancelAction).pdButton(tip: tip) }
}

/// Beside Save while a stored item has an unsaved edit, which would else come back after every quit.
struct DiscardEdit<Edit: SettingsEdits.KeptEdit>: View {
    let edit: Edit
    let clearNote: () -> Void
    var body: some View {
        if !edit.isClean {
            Button("Discard Edit") {
                edit.follow(edit.base)  // clean again, so `Kept` brings in what is stored by now
                clearNote()
            }
            .pdButton(tip: localized("Drop the unsaved edit"))
        }
    }
}

/// A command to type or paste: code, one line high, up to four.
struct CommandField: View {
    @Binding var text: String
    let prompt: String
    var lines = 1
    @State private var height: CGFloat = 0

    var body: some View {
        PDBlock {
            VStack(alignment: .leading, spacing: 5) {
                Text("Command").font(PDType.font(13, .medium)).accessibilityHidden(true)
                TextField("Command", text: $text, prompt: example(prompt), axis: lines > 1 ? .vertical : .horizontal).labelsHidden()
                    .font(.system(size: 12, design: .monospaced)).fontDesign(.monospaced).lineLimit(1...lines)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    .pdField(height: height < 20 ? 24 : height + 12)
            }
        }
    }
}

/// Example words in an empty field, as `PDField` draws them.
func example(_ words: String) -> Text { Text(verbatim: words).foregroundStyle(Theme.look.secondaryInk.opacity(0.85)).fontWeight(.regular) }
