import AppKit
import Carbon.HIToolbox

/// Global keyboard shortcuts via Carbon's RegisterEventHotKey (no Accessibility permission needed).
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    private var refs: [EventHotKeyRef] = []
    fileprivate var handlers: [UInt32: () -> Void] = [:]
    private var installed = false
    var suspended = false

    private func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard status == noErr else { return status }
            let center = HotKeyCenter.shared
            if !center.suspended { DispatchQueue.main.async { center.handlers[hk.id]?() } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    func register(_ keys: [(HotKey, () -> Void)]) {
        installHandler()
        unregisterAll()
        for (i, (key, action)) in keys.enumerated() {
            let id = UInt32(i + 1)
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x57414C59), id: id) // 'WALY'
            if RegisterEventHotKey(key.keyCode, key.modifiers, hkID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                refs.append(ref)
                handlers[id] = action
            }
        }
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        handlers.removeAll()
    }
}

extension HotKey {
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        var symbols = ""
        if flags.contains(.control) { mods |= UInt32(controlKey); symbols += "⌃" }
        if flags.contains(.option) { mods |= UInt32(optionKey); symbols += "⌥" }
        if flags.contains(.shift) { mods |= UInt32(shiftKey); symbols += "⇧" }
        if flags.contains(.command) { mods |= UInt32(cmdKey); symbols += "⌘" }
        // Require a real modifier so plain typing never gets hijacked.
        guard mods & UInt32(controlKey | optionKey | cmdKey) != 0 else { return nil }
        let code = UInt32(event.keyCode)
        self.init(keyCode: code, modifiers: mods, display: symbols + HotKey.keyName(code, event: event))
    }

    static func keyName(_ code: UInt32, event: NSEvent) -> String {
        let special: [UInt32: String] = [
            123: "←", 124: "→", 125: "↓", 126: "↑", 49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 117: "⌦",
            115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        if let s = special[code] { return s }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
}
