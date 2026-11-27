// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Carbon.HIToolbox

/// A system-wide keyboard shortcut. Registering one needs no privacy permission.
@MainActor
final class GlobalHotkey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextIdentifier: UInt32 = 1
    private static var isHandlerInstalled = false
    private static let signature: OSType = 0x554C_4254  // "ULBT"

    private let identifier: UInt32
    private nonisolated(unsafe) var reference: EventHotKeyRef?

    /// - Parameters:
    ///   - keyCode: a virtual key code such as `kVK_ANSI_L`.
    ///   - modifiers: Carbon modifier flags such as `controlKey | optionKey | cmdKey`.
    /// - Returns: `nil` when the system refuses the shortcut. Another application that
    ///   registered the same keys is no cause of that: the system then gives a press to both.
    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        Self.installHandler()
        identifier = Self.nextIdentifier
        Self.nextIdentifier += 1
        let status = RegisterEventHotKey(
            UInt32(keyCode),
            UInt32(modifiers),
            EventHotKeyID(signature: Self.signature, id: identifier),
            GetApplicationEventTarget(),
            0,
            &reference
        )
        guard status == noErr else { return nil }
        Self.actions[identifier] = action
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        Self.actions[identifier] = nil
    }

    deinit {
        guard let reference else { return }
        let id = identifier
        nonisolated(unsafe) let ref = reference
        if Thread.isMainThread {
            UnregisterEventHotKey(ref)
            MainActor.assumeIsolated {
                Self.actions[id] = nil
            }
        } else {
            DispatchQueue.main.async {
                UnregisterEventHotKey(ref)
                Self.actions[id] = nil
            }
        }
    }

    private static func installHandler() {
        guard !isHandlerInstalled else { return }
        isHandlerInstalled = true
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }
                let identifier = hotKeyID.id
                // Carbon delivers hot key events on the main thread.
                MainActor.assumeIsolated {
                    GlobalHotkey.actions[identifier]?()
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            nil
        )
    }
}
