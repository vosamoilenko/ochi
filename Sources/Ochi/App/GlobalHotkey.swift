import AppKit
import Carbon.HIToolbox

/// `RegisterEventHotKey`, not an NSEvent global monitor: the monitor needs Accessibility and cannot consume the keystroke.
@MainActor
final class GlobalHotkey {
    private nonisolated static let signature = OSType(0x4E43_4C50)

    /// One shared handler: returning noErr from an application-target handler consumes the event,
    /// so a second handler would never see its hotkey.
    private static var handlerRef: EventHandlerRef?

    private static var actions: [UInt32: () -> Void] = [:]

    private let hotkeyID: UInt32
    private var hotKeyRef: EventHotKeyRef?

    init(id: UInt32) {
        self.hotkeyID = id
    }

    @discardableResult
    func register(
        keyCode: UInt32,
        modifiers: UInt32,
        exclusive: Bool = false,
        action: @escaping () -> Void
    ) -> Bool {
        unregister()
        guard Self.installSharedHandler() else { return false }

        let id = EventHotKeyID(signature: Self.signature, id: hotkeyID)
        let registered = RegisterEventHotKey(
            keyCode,
            modifiers,
            id,
            GetApplicationEventTarget(),
            exclusive ? OptionBits(kEventHotKeyExclusive) : 0,
            &hotKeyRef
        )
        if registered != noErr {
            NSLog("GlobalHotkey: chord \(hotkeyID) is already taken by another app — \(registered)")
            return false
        }
        Self.actions[hotkeyID] = action
        return true
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        Self.actions[hotkeyID] = nil
    }

    private static func installSharedHandler() -> Bool {
        guard handlerRef == nil else { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &id
                )
                guard id.signature == GlobalHotkey.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                // Carbon calls back on the main thread; this hop only satisfies isolation checking.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { GlobalHotkey.actions[id.id]?() }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &handlerRef
        )
        guard status == noErr else {
            NSLog("GlobalHotkey: could not install event handler — \(status)")
            return false
        }
        return true
    }

    // No deinit cleanup: the refs are non-Sendable and a nonisolated deinit cannot touch them under strict concurrency.
}

@MainActor
final class HotkeySlot {
    private let hotkey: GlobalHotkey
    private let action: () -> Void
    private var active: HotkeyBinding?

    init(_ chord: Chord, action: @escaping () -> Void) {
        self.hotkey = GlobalHotkey(id: chord.hotkeyID)
        self.action = action
    }

    @discardableResult
    func rebind(_ binding: HotkeyBinding) -> Bool {
        if claim(binding) {
            active = binding
            return true
        }
        if let active, claim(active) { return false }
        active = nil
        return false
    }

    func unregister() {
        hotkey.unregister()
        active = nil
    }

    private func claim(_ binding: HotkeyBinding) -> Bool {
        hotkey.register(keyCode: binding.keyCode, modifiers: binding.modifiers, action: action)
    }
}
