import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

struct SendingSettings: View {
    let model: AppModel
    let edits: SettingsEdits
    @State private var deviceTag = ""

    var body: some View {
        PDGroup(String(localized: "sending.group", defaultValue: "Sending", bundle: Texts.bundle, comment: "Settings group: how messages are sent")) {
            PDField(localized("Sender name"),
                    text: Binding(get: { model.engine.config.publish.title }, set: { model.saveSenderName($0) }),
                    prompt: localized("none"), caption: localized("The title over what this Mac sends."))
            PDField(localized("Device tag"), text: Binding(get: { deviceTag }, set: {
                        deviceTag = $0
                        model.saveDeviceTag($0)
                    }), prompt: "ntfybar-mac",
                    caption: localized("One word that marks what comes from this Mac. Give every device its own."),
                    problem: Self.validDeviceTag(deviceTag) == nil ? localized("One word, no commas. Not saved yet.") : "")
            PDLine(localized("Send from Finder"),
                   caption: localized("Right-click files and choose Services › Send with NtfyBar. It opens Publish and sends nothing by itself. Turn it on or off in System Settings › Keyboard › Keyboard Shortcuts… › Services › Files and Folders.")) {
                Button("Open Keyboard Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                }
                .buttonStyle(PDButtonStyle(.quiet, small: true))
            }
        }
        .onOpen(edits) { deviceTag = model.engine.config.publish.deviceTag }
        .onChange(of: model.engine.config.publish.deviceTag) { _, value in deviceTag = value }
    }

    static func validDeviceTag(_ text: String) -> String? {
        let tag = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, !tag.contains(","), !tag.contains(where: \.isWhitespace) else { return nil }
        return tag
    }
}

extension AppModel {
    func saveSenderName(_ name: String) {
        var previous = engine.config.publish.title
        guard name != previous else { return }
        do {
            try engine.update {
                previous = $0.publish.title
                $0.publish.title = name
            }
            if publishDraft.title == previous { publishDraft.title = name }
        } catch {}  // the binding still shows the saved name
    }

    func saveDeviceTag(_ text: String) {
        guard let tag = SendingSettings.validDeviceTag(text), tag != engine.config.publish.deviceTag else { return }
        try? engine.update { $0.publish.deviceTag = tag }
    }
}
