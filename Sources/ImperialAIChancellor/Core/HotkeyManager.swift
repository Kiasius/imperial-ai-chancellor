import Carbon.HIToolbox
import Foundation

@MainActor
final class HotkeyManager {
    private static let signature: OSType = 0x49414348 // 'IACH'
    private var globalHotKeyRefs: [EventHotKeyRef?] = []
    private var cmdNumberHotKeyRefs: [EventHotKeyRef?] = []
    private var isCmdNumberEnabled: Bool = false
    private var eventHandlerRef: EventHandlerRef?

    var onToggleTabBar: (() -> Void)?
    var onSelectTabIndex: ((Int) -> Void)?

    // ANSI key codes for 1...9
    private static let numberKeyCodes: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    private static let spaceKeyCode: UInt32 = 49

    func registerDefaults() {
        unregisterAll()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef, let userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return status }

            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let id = hotKeyID.id
            DispatchQueue.main.async {
                manager.handleHotKey(id: id)
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )

        let globalMods = UInt32(controlKey | optionKey)

        // ID 100 = Control + Option + Space -> Toggle/Summon Tab Bar globally
        if let ref = registerHotKey(id: 100, keyCode: Self.spaceKeyCode, modifiers: globalMods) {
            globalHotKeyRefs.append(ref)
        }

        // ID 1...9 = Control + Option + 1..9 -> Always-available global tab switch fallback
        for (index, keyCode) in Self.numberKeyCodes.enumerated() {
            if let ref = registerHotKey(id: UInt32(index + 1), keyCode: keyCode, modifiers: globalMods) {
                globalHotKeyRefs.append(ref)
            }
        }
    }

    /// Dynamically enables/disables Command + 1..9 shortcuts.
    /// When enabled only while AI workspace / tab bar is active, Safari/Chrome/Finder retain their own ⌘1..9.
    func setCommandNumberHotkeysEnabled(_ enabled: Bool) {
        guard enabled != isCmdNumberEnabled else { return }
        isCmdNumberEnabled = enabled

        if enabled {
            let cmdMod = UInt32(cmdKey)
            for (index, keyCode) in Self.numberKeyCodes.enumerated() {
                // ID 201...209 = Command + 1..9
                if let ref = registerHotKey(id: UInt32(201 + index), keyCode: keyCode, modifiers: cmdMod) {
                    cmdNumberHotKeyRefs.append(ref)
                }
            }
        } else {
            for ref in cmdNumberHotKeyRefs {
                if let ref {
                    UnregisterEventHotKey(ref)
                }
            }
            cmdNumberHotKeyRefs.removeAll()
        }
    }

    func unregisterAll() {
        setCommandNumberHotkeysEnabled(false)

        for ref in globalHotKeyRefs {
            if let ref {
                UnregisterEventHotKey(ref)
            }
        }
        globalHotKeyRefs.removeAll()

        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func registerHotKey(id: UInt32, keyCode: UInt32, modifiers: UInt32) -> EventHotKeyRef? {
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        return status == noErr ? ref : nil
    }

    private func handleHotKey(id: UInt32) {
        if id == 100 {
            onToggleTabBar?()
        } else if id >= 1 && id <= 9 {
            onSelectTabIndex?(Int(id - 1))
        } else if id >= 201 && id <= 209 {
            onSelectTabIndex?(Int(id - 201))
        }
    }
}
