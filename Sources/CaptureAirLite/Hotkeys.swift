import Carbon

private let liteSignature: OSType = 0x43414C54

@MainActor
final class Hotkeys {
    private var handler: EventHandlerRef?
    private var registrations: [EventHotKeyRef] = []
    private let perform: (Int) -> Void

    init(bindings: [(id: Int, key: Int)], perform: @escaping (Int) -> Void) {
        self.perform = perform
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == liteSignature else { return OSStatus(eventNotHandledErr) }
            let hotkeys = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
            let action = Int(id.id)
            Task { @MainActor in hotkeys.perform(action) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return }
        for binding in bindings {
            var registration: EventHotKeyRef?
            let id = EventHotKeyID(signature: liteSignature, id: UInt32(binding.id))
            if RegisterEventHotKey(UInt32(binding.key), UInt32(controlKey | optionKey), id,
                                   GetApplicationEventTarget(), 0, &registration) == noErr,
               let registration {
                registrations.append(registration)
                registeredIDs.insert(binding.id)
            }
        }
    }

    private(set) var registeredIDs: Set<Int> = []

    func stop() {
        for registration in registrations { UnregisterEventHotKey(registration) }
        registrations.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
