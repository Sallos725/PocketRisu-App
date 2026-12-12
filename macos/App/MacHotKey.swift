import Carbon
import Foundation

/// Static Carbon event handler callback — does not capture Swift context,
/// safely forwarding the hot key press back onto the main actor.
private func pocketRisuCarbonHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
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
    guard status == noErr,
          hotKeyID.signature == MacHotKeyManager.hotKeySignature,
          hotKeyID.id == MacHotKeyManager.hotKeyIdentifier else {
        return OSStatus(eventNotHandledErr)
    }

    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            MacHotKeyManager.shared.handleTriggered()
        }
    }
    return noErr
}

/// Owns the raw Carbon references and ensures they are unregistered on deinit
/// without touching `@MainActor`-isolated state from a nonisolated `deinit`.
private final class CarbonHotKeyHandle {
    var hotKeyRef: EventHotKeyRef?
    var handlerRef: EventHandlerRef?

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = handlerRef {
            RemoveEventHandler(handler)
            handlerRef = nil
        }
    }

    deinit {
        unregister()
    }
}

/// Registers a global macOS shortcut (`Option + Space`, `kVK_Space` + `optionKey`)
/// via Carbon `RegisterEventHotKey` — works across all Spaces without requiring
/// Accessibility permissions.
@MainActor
final class MacHotKeyManager: ObservableObject {
    static let shared = MacHotKeyManager()

    /// Four-character signature `'PRSU'` (`0x50525355`).
    nonisolated static let hotKeySignature: OSType = 0x50525355
    nonisolated static let hotKeyIdentifier: UInt32 = 1

    @Published private(set) var isRegistered: Bool = false

    var onTrigger: (() -> Void)?

    private let handle = CarbonHotKeyHandle()

    private init() {}

    func setEnabled(_ enabled: Bool) {
        if enabled {
            register()
        } else {
            unregister()
        }
    }

    func register() {
        guard !isRegistered else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        var handlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            pocketRisuCarbonHotKeyHandler,
            1,
            &eventSpec,
            nil,
            &handlerRef
        )
        guard installStatus == noErr, let handlerRef else {
            isRegistered = false
            return
        }

        let hotKeyID = EventHotKeyID(
            signature: Self.hotKeySignature,
            id: Self.hotKeyIdentifier
        )

        var hotKeyRef: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr, let hotKeyRef else {
            RemoveEventHandler(handlerRef)
            isRegistered = false
            return
        }

        handle.handlerRef = handlerRef
        handle.hotKeyRef = hotKeyRef
        isRegistered = true
    }

    func unregister() {
        handle.unregister()
        isRegistered = false
    }

    func handleTriggered() {
        onTrigger?()
    }
}
