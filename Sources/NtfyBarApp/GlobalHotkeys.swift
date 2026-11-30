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
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var handler: EventHandlerRef?

    /// Registers what the config asks for. Cheap when the shortcuts didn't change (most config saves).
    func apply(_ config: Config) {
        lastConfig = config
        let plan = HotkeyPlan(config: config)
        guard !suspended, plan != applied else { return }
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
                    ? "\(b.hotkey.symbols) is used by another app." : "Couldn't turn on \(b.hotkey.symbols) (error \(status))."
                Log.app.error("hotkey registration failed: \(status, privacy: .public)")
            }
        }
        self.problems = problems
    }

    /// While a recorder listens: a registered combo would fire instead of being recorded.
    func setSuspended(_ on: Bool) {
        guard on != suspended else { return }
        suspended = on
        if on {
            unregisterAll()
        } else if let lastConfig {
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
