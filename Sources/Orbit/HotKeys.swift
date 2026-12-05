import Carbon
import AppKit

/// System-wide shortcuts via Carbon (no Accessibility permission needed).
enum HotKeys {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef?] = []
    private static var installed = false

    static let ctrlOpt = UInt32(controlKey | optionKey)

    private static func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        _ = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if status == noErr {
                let id = hk.id
                DispatchQueue.main.async { HotKeys.handlers[id]?() }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    static func register(_ keyCode: Int, modifiers: UInt32 = HotKeys.ctrlOpt, _ handler: @escaping () -> Void) {
        install()
        let id = UInt32(handlers.count + 1)
        handlers[id] = handler
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4F52_4254), id: id) // 'ORBT'
        _ = RegisterEventHotKey(UInt32(keyCode), modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}
