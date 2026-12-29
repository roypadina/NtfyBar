import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// Custom About window (the standard panel's fixed-height credits box clipped the text).
@MainActor enum AboutWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            w.title = localized("About NtfyBar")
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        if let window { AccessoryWindows.shared.show(window) }
    }
}

struct AboutView: View {
    private let info = Bundle.main.infoDictionary ?? [:]

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: PDApp.icon ?? NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)

            VStack(spacing: 2) {
                Text("NtfyBar").font(PDType.sentence)
                Text("Version \(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))")
                    .font(.callout)
                    .foregroundStyle(Theme.look.secondaryInk)
                Button("Check for Updates…") { Updates.check() }.pdButton(tip: localized("Look for a newer version")).padding(.top, 4)
            }

            VStack(spacing: 8) {
                Text("Made by Roy Padina").font(PDType.title)
                Text("I'm a software engineer from Israel who builds small, focused Mac tools to fix the little annoyances in my own day — then shares them free and open source.")
                Text("If this app saves you time, a coffee on Ko-fi keeps the next one coming. ☕")
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Link(destination: URL(string: "https://ko-fi.com/roypadina")!) {
                    Text("Support on Ko-fi ☕").frame(minWidth: 140)
                }
                .pdButton(.filled, tip: localized("Open Ko-fi in the browser"))

                Link(destination: URL(string: "https://github.com/roypadina/NtfyBar")!) {
                    Text("GitHub").frame(minWidth: 70)
                }
                .pdButton(tip: localized("Open the source code in the browser"))
            }

            Link("Report an issue", destination: URL(string: "https://github.com/roypadina/NtfyBar/issues")!)
                .font(.callout).foregroundStyle(Theme.look.accent)
            Button("NtfyBar Guide") { GuideWindow.showTour() }
                .buttonStyle(.link)
                .font(.callout).foregroundStyle(Theme.look.accent)
                .help("A short tour of topics, popups, shortcuts, rules and History")

            Divider()

            VStack(spacing: 8) {
                Text("Have an idea, or want to help build it?").font(PDType.title)
                Text("Feature requests and pull requests are welcome. Ko-fi supporters go to the front of the queue.")
                    .font(.callout)
                    .foregroundStyle(Theme.look.secondaryInk)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Link(destination: URL(string: "https://github.com/roypadina/NtfyBar/issues/new?template=feature_request.yml")!) {
                        Text("Request a feature").frame(minWidth: 120)
                    }
                    .pdButton(tip: localized("Open the form on GitHub"))

                    Link(destination: URL(string: "https://github.com/roypadina/NtfyBar/blob/main/CONTRIBUTING.md")!) {
                        Text("Contribute").frame(minWidth: 90)
                    }
                    .pdButton(tip: localized("How to help, on GitHub"))
                }
            }

            VStack(spacing: 2) {
                Text("© Roy Padina · MIT")
                Text("Emoji shortcodes from ntfy (Apache-2.0) and GitHub gemoji (MIT). Not affiliated with ntfy.")
            }
            .font(.caption)
            .foregroundStyle(Theme.look.secondaryInk)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.look.ink)
        .padding(24)
        .frame(width: 380)
        .windowLook()
    }
}
