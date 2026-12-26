import NtfyBarCore
import SwiftUI

struct NtfyBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The bell is AppKit (`StatusItem`) and so is every window; this never-inserted scene only carries the main menu's commands.
        MenuBarExtra("NtfyBar", isInserted: .constant(false)) { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { SettingsWindow.show() }.keyboardShortcut(",")
                }
            }
    }

    static let koFiURL = URL(string: "https://ko-fi.com/roypadina")!
    static let repoURL = URL(string: "https://github.com/roypadina/NtfyBar")!
}
