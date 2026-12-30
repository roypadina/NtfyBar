import NtfyBarCore
import ServiceManagement
import PadinaDesignSystem
import SwiftUI

/// First-launch welcome (MBX-18): why the app exists, how to use it, how to get back in without the icon
/// (MBX-8, MBX-9) and the login item (MBX-17). Shown once from AppDelegate, again from Settings > About.
@MainActor
enum WelcomeWindow {
    private static var window: NSWindow?
    static var isShowing: Bool { window?.isVisible == true }  // the guide waits for it

    static func showOnce() {
        guard !UserDefaults.standard.bool(forKey: "didShowWelcome") else { return }
        UserDefaults.standard.set(true, forKey: "didShowWelcome")
        show()
    }

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: WelcomeView(
                onOpenSettings: {
                    window?.close()
                    SettingsWindow.show(.topics)
                },
                onDone: { window?.close() })))
            w.title = localized("Welcome")
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            // Release on close: a kept-alive window keeps the login toggle's activation subscription running.
            Task { @MainActor in
                for await _ in NotificationCenter.default.notifications(named: NSWindow.willCloseNotification, object: w) { break }
                if window === w { window = nil }
            }
        }
        if let window {
            UsageData.holdUntilClosed(window)
            AccessoryWindows.shared.show(window)
        }
    }
}

struct WelcomeView: View {
    let onOpenSettings: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: PDApp.icon ?? NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to NtfyBar").font(PDType.sentence)
                    Text("Scripts and servers send ntfy push messages with one HTTP request. NtfyBar shows them on your Mac, as a notification or a popup that stays until you act.")
                        .foregroundStyle(Theme.look.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
            }
            row("bell", localized("NtfyBar lives in the menu bar."),
                localized("Click the bell for recent messages, History, Publish and Settings; right-click it for the menu. The number next to it counts unread messages."))
            row("bell.badge", localized("Each topic decides what happens."),
                localized("Add a topic in Settings > Topics, then pick what its messages do: a notification, a popup that stays, a copy to the clipboard, or nothing."))
            row("questionmark.circle", localized("Icon missing?"),
                localized("Open NtfyBar again from Applications to get Settings, or check System Settings > Menu Bar."))
            PDGroup { LaunchAtLoginToggle() }
            UsageDataWelcomeToggle()
            SupportBox()
            HStack {
                Button("Open Settings", action: onOpenSettings).pdButton(tip: localized("Add your first topic"))
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction).pdButton(.filled, tip: localized("Close this window (↩)"))
            }
        }
        .foregroundStyle(Theme.look.ink)
        .padding(24)
        .frame(width: UsageData.endpoint().isEmpty ? 440 : 480)
        .windowLook()
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            PDCircle(.news, icon: PDIcon(symbol), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PDType.title)
                Text(detail).foregroundStyle(Theme.look.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Quiet Ko-fi box (house style H1): the app's own next step stays the primary button, so this one is quiet.
struct SupportBox: View {
    var body: some View {
        PDGroup {
            PDLine(localized("Free and open source"), caption: localized("If NtfyBar saves you time, a coffee on Ko-fi keeps the next one coming."), strong: true) {
                Link("Support on Ko-fi ☕", destination: NtfyBarApp.koFiURL).pdButton(tip: localized("Open Ko-fi in the browser"))
            }
        }
    }
}

/// Settings > General and the welcome window (MBX-17): user action only, status re-read on activation.
struct LaunchAtLoginToggle: View {
    @State private var status = SMAppService.mainApp.status

    var body: some View {
        Group {
            PDToggle(localized("Open at Login"), caption: status == .notFound ? localized("Move NtfyBar to Applications to open it at login.") : "", isOn: Binding(
                get: { status == .enabled },
                set: { on in
                    try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    status = SMAppService.mainApp.status
                }))
            if status == .requiresApproval {
                PDBlock {
                    Button("Allow in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        .pdButton(small: true, tip: localized("Opens System Settings, where macOS asks for your OK"))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status  // the user may change it in System Settings
        }
    }
}

/// The switch with one short line, for the Welcome window. The same in every app.
private struct UsageDataWelcomeToggle: View {
    @State private var on = UsageData.enabled

    private var binding: Binding<Bool> {
        Binding(get: { on }, set: { value in
            on = value
            UsageData.enabled = value
        })
    }

    var body: some View {
        if !UsageData.endpoint().isEmpty {
            PDGroup {
                PDToggle(
                    localized("Share anonymous usage data"),
                    caption: localized("Once a day, with a random ID: app and macOS versions, settings, use counts and which of my other apps are installed. Change it later in Settings › General › Usage Data."),
                    isOn: binding
                )
            }
        }
    }
}
