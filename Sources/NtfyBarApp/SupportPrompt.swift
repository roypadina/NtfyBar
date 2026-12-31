import AppKit
import CoreAudio
import CoreGraphics
import NtfyBarCore
import SwiftUI

// Private API, no public header: resolved lazily via dlsym (MeetAlert's isAway), so a future macOS
// without the symbol just loses the screen-lock check instead of failing to launch.
private typealias CGSessionCopyCurrentDictionaryFn = @convention(c) () -> CFDictionary?
private let cgSessionCopyCurrentDictionary: CGSessionCopyCurrentDictionaryFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSessionCopyCurrentDictionary") else { return nil }
    return unsafeBitCast(sym, to: CGSessionCopyCurrentDictionaryFn.self)
}()

/// When the Ko-fi card shows. The moment: the user just handled one of NtfyBar's notifications
/// (a popup button or a banner click); the card follows ~5 s later if nothing else of NtfyBar's is
/// on screen. The ask rules themselves are SupportPromptState (Core, unit-tested).
@MainActor @Observable
final class SupportPrompt {
    var showing = false  // mirrored in the status menu: the card never takes keyboard focus
    var feedbackShowing = false  // same, for the "tell me what's missing" card
    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private var pending: Task<Void, Never>?

    init(engine: Engine) {
        self.engine = engine
    }

    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// The first launch of a version with the card starts its 7-day wait. A window of ours taking focus (Settings,
    /// the Sparkle update window) or the user leaving (sleep, screen lock) drops a pending try and closes a card on
    /// screen as "Ask me in 2 weeks".
    func start() {
        if engine.supportPrompt.installDate == nil { engine.supportPrompt.installDate = Date() }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            // Popups are keyable panels that can't become main: clicking one is the moment itself, not a window taking over.
            guard (note.object as? NSWindow)?.canBecomeMain == true else { return }
            MainActor.assumeIsolated { self?.makeWay() }
        }
        let makeWay: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.makeWay() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                                          queue: .main, using: makeWay)
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil,
                                                            queue: .main, using: makeWay)
    }

    func makeWay() {
        pending?.cancel()
        SupportPanel.interrupt()
    }

    /// The user just handled `m` from NtfyBar; `action` = more than a dismiss. One try per moment: a newer
    /// moment replaces a pending one. Never after a high-priority or urgent message.
    /// A whole group cleared with × is triage (often after a flood), not a moment for the card: drop a pending try.
    func bulkDismissed() { pending?.cancel() }

    func handled(_ m: Message, action: Bool) {
        if action { engine.supportPrompt.actions += 1; UsageData.count("actions") }
        pending?.cancel()
        guard Self.isMoment(m) else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.maybeShow()
        }
    }

    /// Not high-priority or urgent, and fresh: a message up to 5 min late is handled live since 1.14.0
    /// (after wake, a network change or a restart) — the user is catching up then. 60 s allows for clock drift.
    static func isMoment(_ m: Message) -> Bool {
        m.priority < 4 && m.receivedAt.timeIntervalSince1970 - Double(m.ntfy.time) < 60
    }

    /// A server turned NtfyBar away (sign-in rejected or a redirect): the menu shows an error, so not a moment.
    static func serverError<S: Sequence>(_ states: S) -> Bool where S.Element == NtfyStream.State {
        states.contains { if case .authFailed = $0 { true } else if case .redirected = $0 { true } else { false } }
    }

    private func maybeShow() {
        let now = Date()
        // Not now: a popup or window of NtfyBar's on screen (Welcome too), a high-priority or urgent message
        // in the last 10 min, messages still arriving, a call (mic in use), nobody at the desk, or nobody settled
        // (typed in the last 2 s, a menu open, a mouse button down). Skipped, not queued: the next handled
        // notification tries again.
        guard !showing, !feedbackShowing, PopupPanel.count == 0, !StatusItem.shared.popoverShown, !GuideWindow.isShowing, !GuideLauncher.quietForSupport(now: now),
              !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }),
              !Self.serverError(engine.streamStates.values),
              !engine.recent.contains(where: { $0.priority >= 4 && $0.receivedAt > now.addingTimeInterval(-600) }),
              engine.recent.filter({ $0.receivedAt > now.addingTimeInterval(-180) }).count <= 1,
              !Self.micInUse(),
              !Self.isAway(),
              Self.idleSeconds(.keyDown) > 2, RunLoop.main.currentMode != .eventTracking, !Self.menuOpen(),
              NSEvent.pressedMouseButtons == 0,
              let installDate = engine.supportPrompt.installDate else { return }
        // Feedback card first (it asks for words, not money); the two cards stay ≥ 14 days apart.
        // "Uses" = messages NtfyBar delivered, the same count the Ko-fi card goes by.
        if FeedbackPromptStore.state.mayAsk(now: now, installDate: installDate, uses: engine.supportPrompt.delivered,
                                            otherCardShownAt: engine.supportPrompt.shownAt.max()) {
            FeedbackPromptStore.state.recordShown(now)
            return presentFeedback()
        }
        if let feedbackShown = FeedbackPromptStore.state.shownAt.max(), now < feedbackShown.addingTimeInterval(14 * 86400) { return }
        if FeedbackPromptStore.state.holdsSupportAsk(now: now, appVersion: Self.appVersion) { return }
        guard engine.supportPrompt.mayAsk(now: now, appVersion: Self.appVersion) else { return }
        engine.supportPrompt.recordShown(now)
        present()
    }

    /// `record: false` = the ⌥ menu preview: the real card, but the ask bookkeeping stays untouched.
    func presentFeedback(record: Bool = true) {
        guard !feedbackShowing, !showing else { return }
        feedbackShowing = true
        var answered = false  // answering opens the form, which interrupts the card: only the first answer counts
        FeedbackCardPanel.show(appName: "NtfyBar", accent: Theme.info, onAccent: Theme.onSignal, hasRelay: !FeedbackWindow.app.endpoint.isEmpty,
                               giveUp: { Self.idleSeconds() > 120 || Self.micInUse() },
                               onAnswer: { [weak self] answer in
                                   guard !answered else { return }
                                   answered = true
                                   self?.answerFeedback(answer, record: record)
                               },
                               onClosed: { [weak self] in self?.feedbackShowing = false })
    }

    private func answerFeedback(_ answer: FeedbackPromptState.Answer, record: Bool) {
        if record {
            let name = switch answer { case .report: "feedbackCard_report"; case .notNow: "feedbackCard_notNow"; case .never: "feedbackCard_never" }
            UsageData.count(name)
            FeedbackPromptStore.state.record(answer, now: Date())
        }
        if case .report(let kind) = answer { FeedbackWindow.show(kind) }
    }

    /// A bug report reached GitHub: the Ko-fi card waits until the next version or 30 days.
    func recordBugSent() {
        FeedbackPromptStore.state.recordBugSent(now: Date(), appVersion: Self.appVersion)
    }

    /// `record: false` = the ⌥ menu preview: shows the real card but never touches the ask bookkeeping.
    func present(record: Bool = true) {
        guard !showing, !feedbackShowing else { return }
        showing = true
        SupportPanel.show(delivered: engine.supportPrompt.delivered, actions: engine.supportPrompt.actions,
                          since: engine.supportPrompt.installDate,
                          onAnswer: { [weak self] answer in self?.answer(answer, record: record) },
                          onClosed: { [weak self] in self?.showing = false })
    }

    private func answer(_ answer: SupportPromptState.Answer, record: Bool) {
        if answer == .support { NSWorkspace.shared.open(NtfyBarApp.koFiURL) }
        guard record else { return }
        let name = switch answer { case .support: "supportCard_tip"; case .snooze: "supportCard_snooze"; case .never: "supportCard_never" }
        UsageData.count(name)
        engine.supportPrompt.record(answer, now: Date(), appVersion: Self.appVersion)
    }

    /// Idle for more than 2 minutes, or the screen is locked.
    private static func isAway() -> Bool {
        if let fn = cgSessionCopyCurrentDictionary, let session = fn() as? [String: Any],
           session["CGSSessionScreenIsLocked"] as? Bool == true { return true }
        return idleSeconds() > 120
    }

    /// Seconds since the last input (or since the last key press), from the hardware's view.
    static func idleSeconds(_ type: CGEventType = CGEventType(rawValue: ~0)!) -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type)
    }

    /// Another app's menu is on screen (a pop-up-menu-level window). Reads only layer, owner pid and alpha, which
    /// need no Screen Recording permission (window names would).
    private static func menuOpen() -> Bool {
        let me = Int(getpid()), level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .contains {
                $0[kCGWindowLayer as String] as? Int == level && $0[kCGWindowOwnerPID as String] as? Int != me
                    && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
            }
    }

    /// Some app is recording from the default input device (a call, a recording). Errors read as "not in use".
    static func micInUse() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}

/// The floating receipt card, top-right under the menu bar. Borderless, so it can never become key:
/// no keystroke can reach its buttons (a stray Return must not tip or opt out). Keyboard and
/// VoiceOver users get the same three actions in the status menu instead.
@MainActor
enum SupportPanel {
    private static var panel: FloatingCardPanel?
    private static var onAnswer: ((SupportPromptState.Answer) -> Void)?
    private static var onClosed: (() -> Void)?
    /// Transparent room around the card: shadow on top/right, coffee burst on left/bottom.
    static let insets = EdgeInsets(top: 12, leading: 48, bottom: 48, trailing: 12)

    static func show(delivered: Int, actions: Int, since: Date? = nil,
                     onAnswer: @escaping (SupportPromptState.Answer) -> Void,
                     onClosed: @escaping () -> Void) {
        guard panel == nil else { return }
        let location = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) ?? NSScreen.main else {
            return onClosed()
        }
        let p = FloatingCardPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false  // Swift owns it via `panel`
        p.isFloatingPanel = true
        p.level = .floating  // above apps; a new NtfyBar popup closes the card anyway (interrupt)
        p.hasShadow = false  // the card draws its own; a window shadow would outline the transparent margin
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = NSHostingView(rootView: SupportPromptView(delivered: delivered, actions: actions, since: since))
        p.contentView = host
        let size = host.fittingSize
        let visible = screen.visibleFrame  // card lands 12pt in from the top-right corner (= the insets)
        p.setFrame(NSRect(x: visible.maxX - size.width, y: visible.maxY - size.height,
                          width: size.width, height: size.height), display: false)
        p.enableMoving(on: screen, insets: insets)
        p.orderFrontRegardless()
        panel = p
        self.onAnswer = onAnswer
        self.onClosed = onClosed
        Task { @MainActor in  // unanswered 5 min, 2 min without input (walked off) or a call started: fades as "Ask me in 2 weeks"
            var ticks = 20
            while ticks > 0 {
                try? await Task.sleep(for: .seconds(15))
                guard panel === p else { return }
                guard p.popupMove?.isDragging != true else { continue }
                ticks -= 1
                if SupportPrompt.idleSeconds() > 120 || SupportPrompt.micInUse() { break }
            }
            if panel === p { interrupt() }
        }
        let announcement = if let date = SupportPromptView.sinceText(since) {
            String(localized: "NtfyBar: \(delivered) notifications delivered to your Mac since \(date). Tip a coffee on Ko-fi? Options are in the NtfyBar menu.")
        } else {
            String(localized: "NtfyBar: \(delivered) notifications delivered to your Mac. Tip a coffee on Ko-fi? Options are in the NtfyBar menu.")
        }
        AccessibilityNotification.Announcement(announcement).post()
    }

    /// One answer per card (button or menu). Records it; the caller animates and closes.
    static func respond(_ answer: SupportPromptState.Answer) {
        onAnswer?(answer)
        onAnswer = nil
    }

    /// NtfyBar's own UI appeared (a popup or a window): a card still unanswered counts as "Ask me in 2 weeks".
    static func interrupt() {
        if FeedbackCardPanel.isShowing { FeedbackCardPanel.answer(.notNow) }  // the feedback card yields the same way
        guard panel != nil else { return }
        respond(.snooze)
        close()
    }

    static func close() {
        guard let p = panel else { return }
        panel = nil
        p.popupMove?.detach()
        onAnswer = nil
        let closed = onClosed
        onClosed = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 0
        }, completionHandler: {
            // close + drop the view: a hidden panel keeps rendering its loops (MeetAlert CPU leak)
            p.contentView = nil
            p.close()
            Task { @MainActor in closed?() }
        })
    }

    /// Snooze: slide the window so the (SwiftUI-shrinking) card ends on the menu-bar icon.
    static func flyToStatusItem(duration: TimeInterval) {
        guard let p = panel, let target = StatusItem.shared.iconWindow?.frame else { return }
        let card = NSRect(x: p.frame.minX + insets.leading, y: p.frame.minY + insets.bottom,
                          width: p.frame.width - insets.leading - insets.trailing,
                          height: p.frame.height - insets.top - insets.bottom)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.55, 0, 0.8, 0.2)
            p.animator().setFrameOrigin(NSPoint(x: p.frame.minX + target.midX - card.midX,
                                                y: p.frame.minY + target.midY - card.midY))
        }
    }

    /// One accent-coloured flash behind the menu-bar icon, as the snoozed card lands in it.
    static func pulseStatusItem() {
        guard let view = StatusItem.shared.iconWindow?.contentView else { return }
        view.wantsLayer = true
        view.layer?.cornerRadius = 5
        let pulse = CAKeyframeAnimation(keyPath: "backgroundColor")
        let red = NSColor(red: 1.00, green: 0.37, blue: 0.36, alpha: 0.9).cgColor  // Ko-fi red #FF5E5B
        pulse.values = [NSColor.clear.cgColor, red, NSColor.clear.cgColor]
        pulse.keyTimes = [0, 0.3, 1]
        pulse.duration = 0.9
        view.layer?.add(pulse, forKey: "supportPulse")
    }
}

/// The receipt: prints out of a slot, itemises what NtfyBar did, ends in "TIP? ☕ optional".
struct SupportPromptView: View {
    let delivered: Int
    let actions: Int
    /// Counting starts at the update that added the card: the title says since when (house rule: literally true).
    var since: Date? = nil
    var settled = false  // start fully printed, no entry animation (screenshot renders)

    /// "30 Nov", or "30 Nov 2026" when not this year.
    static func sinceText(_ date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var shown = false
    @State private var printed: CGFloat = 0  // 0 = paper inside the slot, 1 = fully out
    @State private var paperHeight: CGFloat = 0
    @State private var buttonsShown = false
    @State private var sheen: CGFloat = -1  // sheen band position across the Support button, -1…1
    @State private var answered = false
    @State private var bursting = false
    @State private var thanked = false
    @State private var leaving = false  // never / final fade: scale 0.94 + fade
    @State private var flying = false  // snooze: shrink toward the menu-bar icon

    private static let width: CGFloat = 340
    private static let radius: CGFloat = 18
    private var title: String {
        if let date = Self.sinceText(since) {
            return String(localized: "\(delivered) notifications since \(date).\nStraight to your Mac. 🎯")
        }
        return String(localized: "\(delivered) notifications.\nStraight to your Mac. 🎯")
    }  // 2 even lines; one line wraps the 🎯 alone

    var body: some View {
        card
            .scaleEffect(flying ? 0.06 : leaving ? 0.94 : 1)
            .opacity(flying || leaving || !(shown || settled) ? 0 : 1)
            .padding(SupportPanel.insets)
            .task { await sheenLoop() }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        return ZStack {
            receipt.opacity(thanked ? 0 : 1)
            if thanked { thanks }  // same card size: content crossfades, nothing jumps
        }
        .padding(14)
        .frame(width: Self.width)
        .background {
            shape.fill(Theme.look.hero)  // the paper stands out on it
            .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
        }
        .overlay(shape.strokeBorder(contrast == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.look.stroke),
                                    lineWidth: contrast == .increased ? 2 : 1))
        .overlay { if bursting { CoffeeBurst() } }
    }

    private var receipt: some View {
        VStack(spacing: 0) {
            Capsule()  // the printer slot
                .fill(LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom))
                .frame(height: 9)
                .zIndex(1)  // the paper slides out from under the slot
                .accessibilityHidden(true)
            paper  // measured first, then printed: the card stays invisible until then (no full-paper flash)
                .background(GeometryReader { g in Color.clear.onAppear { paperHeight = g.size.height; enter() } })
                .offset(y: -(1 - (settled ? 1 : printed)) * (paperHeight + 9))  // + the torn edge
                .padding(.bottom, 9)  // room for the torn edge
                .clipped()
                .padding(.horizontal, 8)
                .padding(.top, -3)
            buttons.opacity(buttonsShown || settled ? 1 : 0)
        }
    }

    private var paper: some View {
        let ink = Color(red: 0.16, green: 0.15, blue: 0.13)
        let faded = Color(red: 0.36, green: 0.33, blue: 0.29)
        return VStack(spacing: 3) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 22, height: 22)
                .accessibilityHidden(true)
            Text("NTFYBAR ★ RECEIPT").font(.system(size: 11.5, weight: .bold, design: .monospaced)).tracking(1.4)
            Text(Date().formatted(date: .abbreviated, time: .omitted))
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(faded)
                .padding(.bottom, 6)
            if delivered > 0 { row(String(localized: "Notifications delivered"), delivered.formatted()) }  // 0 only in the ⌥ preview
            if actions > 0 { row(String(localized: "Actions taken"), actions.formatted()) }
            row(String(localized: "Price paid"), String(localized: "$0.00"))
            Divider().overlay(faded.opacity(0.5)).padding(.vertical, 3)
            HStack { Text("TIP?"); Spacer(); Text("☕ optional") }
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
            VStack(spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text("NtfyBar is free, open source and made by one person. Tip the human behind the bell?")
                    .font(.system(size: 11.5)).foregroundStyle(faded)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
            Barcode().fill(ink).frame(height: 22).padding(.horizontal, 20).padding(.top, 8)
                .accessibilityHidden(true)
        }
        .foregroundStyle(ink)
        .padding(EdgeInsets(top: 12, leading: 13, bottom: 12, trailing: 13))
        .background(TornPaper().fill(Color(red: 0.98, green: 0.97, blue: 0.93)).padding(.bottom, -8)
            .shadow(color: .black.opacity(0.15), radius: 3, y: 2))
        .accessibilityElement(children: .combine)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 4) {
            Text(label).fixedSize()  // the leader shrinks, never the label
            Leader().stroke(Color(red: 0.71, green: 0.68, blue: 0.62), style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
                .frame(height: 1)
                .accessibilityHidden(true)
            Text(value).fixedSize()
        }
        .font(.system(size: 11.5, design: .monospaced))
    }

    private var buttons: some View {
        VStack(spacing: 6) {
            Button("Tip a coffee ☕") { answer(.support) }
                .buttonStyle(SupportButtonStyle(prominent: true))
                .overlay { sheenBand }
            HStack(spacing: 6) {
                Button("Ask me in 2 weeks") { answer(.snooze) }.buttonStyle(SupportButtonStyle())
                Button("Nope, don't ask again") { answer(.never) }.buttonStyle(SupportButtonStyle())
            }
            Text("I only ask after you handle a notification — at most 3× a year.")
                .font(.system(size: 10.5)).foregroundStyle(Theme.look.secondaryInk)
                .padding(.top, 3)
        }
        .padding(.top, 4)
        .disabled(answered)
    }

    private var sheenBand: some View {
        GeometryReader { g in
            LinearGradient(colors: [.clear, .white.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: g.size.width * 0.35)
                .offset(x: sheen * g.size.width * 0.9 + g.size.width * 0.325)
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var thanks: some View {
        VStack(spacing: 6) {
            Text("♥").font(.system(size: 40)).foregroundStyle(Theme.kofi)
            Text("Thank you!").font(.system(size: 16, weight: .semibold))
            Text("Opening Ko-fi…").font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }

    // MARK: motion

    private func enter() {
        guard !settled else { return }
        if reduceMotion {
            printed = 1
            buttonsShown = true
            withAnimation(.easeOut(duration: 0.15)) { shown = true }
            return
        }
        withAnimation(.easeOut(duration: 0.15)) { shown = true }
        Task {
            // Stepped jerks, ~1 s total: (target, move seconds) with a short hold after each.
            for (target, seconds) in [(0.17, 0.15), (0.43, 0.19), (0.71, 0.20), (1.0, 0.30)] as [(CGFloat, Double)] {
                withAnimation(.easeOut(duration: seconds)) { printed = target }
                try? await Task.sleep(for: .seconds(seconds + 0.06))
            }
            withAnimation(.easeOut(duration: 0.3)) { buttonsShown = true }
        }
    }

    private func sheenLoop() async {
        guard !settled, !reduceMotion else { return }
        for _ in 0..<2 {  // two passes catch the eye once; an endless shine reads as nagging
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, !answered else { return }
            sheen = -1
            withAnimation(.easeInOut(duration: 1.2)) { sheen = 1 }
        }
    }

    private func answer(_ a: SupportPromptState.Answer) {
        guard !answered else { return }
        answered = true
        SupportPanel.respond(a)
        Task {
            switch a {
            case .support:
                bursting = !reduceMotion
                try? await Task.sleep(for: .seconds(reduceMotion ? 0 : 0.35))
                withAnimation(.easeInOut(duration: 0.3)) { thanked = true }
                try? await Task.sleep(for: .seconds(2))
                withAnimation(.easeOut(duration: 0.25)) { leaving = true }
                try? await Task.sleep(for: .seconds(0.25))
            case .snooze where !reduceMotion:
                withAnimation(.timingCurve(0.55, 0, 0.8, 0.2, duration: 0.55)) { flying = true }
                SupportPanel.flyToStatusItem(duration: 0.55)
                try? await Task.sleep(for: .seconds(0.5))
                SupportPanel.pulseStatusItem()
            case .snooze, .never:
                withAnimation(.easeOut(duration: reduceMotion ? 0.15 : 0.25)) { leaving = true }
                try? await Task.sleep(for: .seconds(0.25))
            }
            SupportPanel.close()
        }
    }
}

/// Fill-the-card buttons. Custom on purpose (like SignalButtonStyle): the app is never active, so
/// system bordered buttons would render in their gray inactive look.
private struct SupportButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(cfg: configuration, prominent: prominent)
    }

    private struct StyledButton: View {
        let cfg: Configuration
        let prominent: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: prominent ? 9 : 7, style: .continuous)
            cfg.label
                .font(.system(size: prominent ? 13 : 12, weight: prominent ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .frame(height: prominent ? 34 : 28)
                .foregroundStyle(prominent ? AnyShapeStyle(Theme.onSignal) : AnyShapeStyle(.primary))
                .background(shape.fill(prominent ? AnyShapeStyle(Theme.kofi)
                                                 : AnyShapeStyle(Color.primary.opacity(hover ? 0.14 : 0.08))))
                .contentShape(shape)
                .opacity(prominent && hover ? 0.92 : enabled ? 1 : 0.6)
                .scaleEffect(cfg.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
    }
}

/// Coffee cups and beans flying out of the card's centre, once.
private struct CoffeeBurst: View {
    @State private var fired = false

    var body: some View {
        ZStack {
            ForEach(0..<24, id: \.self) { i in
                let angle = Double(i) * 2.39996  // golden angle: an even, deterministic spread
                let distance = 90 + Double((i * 37) % 80)
                Group {
                    if i % 3 == 0 {
                        Text("☕").font(.system(size: 18))
                    } else {
                        Capsule().fill(Color(red: 0.42, green: 0.24, blue: 0.12)).frame(width: 7, height: 10)
                    }
                }
                .rotationEffect(.degrees(fired ? Double((i * 53) % 360) - 180 : 0))
                .scaleEffect(fired ? 1 : 0.5)
                .offset(x: fired ? cos(angle) * distance : 0, y: fired ? sin(angle) * distance - 20 : 0)
                .opacity(fired ? 0 : 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { withAnimation(.easeOut(duration: 1.2)) { fired = true } }
    }
}

/// Receipt paper with a zig-zag torn bottom edge (8pt teeth).
private struct TornPaper: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let tooth: CGFloat = 12, depth: CGFloat = 8
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - depth))
        var x = r.maxX
        while x > r.minX {
            p.addLine(to: CGPoint(x: max(r.minX, x - tooth / 2), y: r.maxY))
            x -= tooth
            p.addLine(to: CGPoint(x: max(r.minX, x), y: r.maxY - depth))
        }
        p.closeSubpath()
        return p
    }
}

/// Dotted leader between a receipt label and its value.
private struct Leader: Shape {
    func path(in r: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) }
    }
}

/// Decorative barcode: fixed bar widths, so it looks the same every time.
private struct Barcode: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let pattern: [CGFloat] = [2, 1, 1, 3, 2, 1, 3, 1, 1, 2, 1, 1, 2, 3, 1, 2]
        var x = r.minX, i = 0
        while x < r.maxX {
            let bar = pattern[i % pattern.count]
            if i % 2 == 0 { p.addRect(CGRect(x: x, y: r.minY, width: min(bar, r.maxX - x), height: r.height)) }
            x += bar + 1
            i += 1
        }
        return p
    }
}
