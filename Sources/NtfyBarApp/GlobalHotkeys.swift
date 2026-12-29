import AppKit
import Carbon.HIToolbox
import NtfyBarCore
import Observation

/// Per-topic global shortcuts through Carbon `RegisterEventHotKey`: no Accessibility permission, no dependency.
@MainActor
@Observable
final class GlobalHotkeys {
    /// Why a set shortcut isn't active: a config problem (HotkeyPlan) or a failed registration.
    private(set) var problems: [HotkeySlot: String] = [:]
    @ObservationIgnored var onPress: ((HotkeySlot) -> Void)?

    @ObservationIgnored private var refs: [EventHotKeyRef] = []
    @ObservationIgnored private var slots: [UInt32: HotkeySlot] = [:]
    @ObservationIgnored private var applied: HotkeyPlan?
    @ObservationIgnored private var lastConfig: Config?
    @ObservationIgnored private var suspended = 0  // recorders listening right now
    @ObservationIgnored private var retryObserver: NSObjectProtocol?
    @ObservationIgnored private var handler: EventHandlerRef?

    /// Registers what the config asks for. Cheap when the shortcuts didn't change (most config saves).
    func apply(_ config: Config) {
        lastConfig = config
        let plan = HotkeyPlan(config: config)
        guard suspended == 0, plan != applied else { return }
        unregisterAll()
        applied = plan
        installHandlerOnce()
        var problems = plan.problems
        for (i, b) in plan.bindings.enumerated() {
            let id = UInt32(i + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(b.hotkey.keyCode), Self.carbon(b.hotkey.modifiers),
                                             EventHotKeyID(signature: 0x4E54_4642, id: id),  // "NTFB"
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                slots[id] = b.slot
            } else {
                problems[b.slot] = status == eventHotKeyExistsErr
                    ? localized("\(b.hotkey.symbols) is used by another app.") : localized("Couldn't turn on \(b.hotkey.symbols) (error \(Int(status))).")
                Log.app.error("hotkey registration failed: \(status, privacy: .public)")
            }
        }
        self.problems = problems
        retryWhenAnAppQuits(problems.count > plan.problems.count)
    }

    /// A combination another app holds: try again whenever an app quits (it may have been the holder).
    private func retryWhenAnAppQuits(_ on: Bool) {
        guard on else {
            if let retryObserver { NSWorkspace.shared.notificationCenter.removeObserver(retryObserver) }
            retryObserver = nil
            return
        }
        applied = nil  // the same plan registers again on the next apply
        guard retryObserver == nil else { return }
        retryObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let config = self.lastConfig { self.apply(config) } }
        }
    }

    /// A shortcut recorder is listening (the guide waits for it).
    var isRecording: Bool { suspended > 0 }

    /// While a recorder listens: a registered combo would fire instead of being recorded. Counted, so a second
    /// recorder stopping doesn't turn them back on while the first still listens.
    func setSuspended(_ on: Bool) {
        suspended = max(0, suspended + (on ? 1 : -1))
        if on {
            unregisterAll()
        } else if suspended == 0, let lastConfig {
            apply(lastConfig)
        }
    }

    private func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        slots.removeAll()
        applied = nil
    }

    private static func carbon(_ m: Hotkey.Modifiers) -> UInt32 {
        var c: UInt32 = 0
        if m.contains(.control) { c |= UInt32(controlKey) }
        if m.contains(.option) { c |= UInt32(optionKey) }
        if m.contains(.shift) { c |= UInt32(shiftKey) }
        if m.contains(.command) { c |= UInt32(cmdKey) }
        return c
    }

    private func installHandlerOnce() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard let userData else { return noErr }
            let me = Unmanaged<GlobalHotkeys>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated {
                if let slot = me.slots[hotKeyID.id] { me.onPress?(slot) }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}
