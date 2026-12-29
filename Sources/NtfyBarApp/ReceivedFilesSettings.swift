import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

extension Config {
    var shownDownloadFolder: String { (downloadFolder.path as NSString).abbreviatingWithTildeInPath }
}

struct ReceivedFilesSettings: View {
    let model: AppModel
    let engine: Engine
    @State private var couldNotSave = false

    var body: some View {
        PDGroup(localized("Received files")) {
            PDLine(localized("Save them to"), problem: couldNotSave ? localized("Couldn't save the download folder.") : "") {
                HStack(spacing: PDSpace.gap) {
                    Text(engine.config.shownDownloadFolder).foregroundStyle(Theme.look.secondaryInk)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Button("Change…", action: change).pdButton(small: true, tip: localized("Choose where to save received files"))
                    Button("Open") { model.performer.openFolder(engine.config.downloadFolder) }
                        .pdButton(small: true, tip: localized("Open Downloads"))
                }
            }
        }
    }

    private func change() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = engine.config.downloadFolder
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try engine.update { $0.downloadDir = url.path }
                couldNotSave = false
            } catch { couldNotSave = true }
        }
    }
}
