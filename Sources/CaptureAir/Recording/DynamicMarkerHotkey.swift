import Carbon

// MARK: - Dynamic Marker Hotkey (⌥⇧M active ONLY while recording)

@MainActor
final class DynamicMarkerHotkey {
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var onTrigger: (() -> Void)?
    private let signature: OSType = 0x43414D4B // CAMK

    func start(onTrigger: @escaping () -> Void) {
        stop()
        self.onTrigger = onTrigger
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, ctx in
            guard let event, let ctx else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let err = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard err == noErr, id.signature == 0x43414D4B else { return OSStatus(eventNotHandledErr) }
            let box = Unmanaged<DynamicMarkerHotkey>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in box.onTrigger?() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return }
        let hkID = EventHotKeyID(signature: signature, id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_M), UInt32(optionKey | shiftKey), hkID,
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &hotKey
        )
    }

    func stop() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
        onTrigger = nil
    }
}
