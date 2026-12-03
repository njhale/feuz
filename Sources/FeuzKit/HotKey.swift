import Carbon

// HotKey registers a system-wide keyboard shortcut. Carbon hot keys need no Accessibility permission,
// unlike event taps.
@MainActor
final class HotKey {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false
    private static var nextID: UInt32 = 1

    private var ref: EventHotKeyRef?
    private let id: UInt32

    // ⌃⇧⌘T opens the New Timer panel and ⌃⇧⌘H toggles the history.
    static let newTimer = (keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(controlKey | shiftKey | cmdKey))
    static let history = (keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | shiftKey | cmdKey))

    init?(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        Self.installDispatcher()
        id = Self.nextID
        Self.nextID += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x4645_555A), id: id) // "FEUZ"
        guard RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr else {
            return nil
        }
        Self.handlers[id] = handler
    }

    // unregister gives the shortcut back to the system.
    func unregister() {
        if let ref {
            UnregisterEventHotKey(ref)
        }
        ref = nil
        Self.handlers[id] = nil
    }

    // installDispatcher installs one Carbon handler that routes every hot key press to its closure.
    private static func installDispatcher() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            let id = hotKeyID.id
            // This is a C callback, so hop back onto the main actor before running the Swift handler.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKey.handlers[id]?() }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
