import AppKit
import Carbon
import Observation

enum ShortcutAction: UInt32, CaseIterable {
    case region = 1
    case window = 2
    case scrolling = 3

    var title: String {
        switch self {
        case .region: "区域截图"
        case .window: "窗口截图"
        case .scrolling: "滚动长截图"
        }
    }

    var defaultKey: String {
        switch self {
        case .region: "A"
        case .window: "W"
        case .scrolling: "L"
        }
    }

    var preferenceKey: String {
        switch self {
        case .region: "regionShortcut"
        case .window: "windowShortcut"
        case .scrolling: "scrollingShortcut"
        }
    }

    var mode: CaptureMode {
        switch self {
        case .region: .region
        case .window: .window
        case .scrolling: .scrolling
        }
    }
}

private let captureAirSignature: OSType = 0x43414952 // CAIR

@MainActor
@Observable
final class Shortcuts {
    static let keys = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init)
    private static let keyCodes: [UInt32] = [
        kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F,
        kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
        kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
        kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
        kVK_ANSI_Y, kVK_ANSI_Z
    ].map(UInt32.init)

    private(set) var choices: [ShortcutAction: String] = [:]
    private(set) var unavailable: Set<ShortcutAction> = []
    private(set) var feedback: String?
    @ObservationIgnored private var eventHandler: EventHandlerRef?
    @ObservationIgnored private var registrations: [ShortcutAction: EventHotKeyRef] = [:]
    @ObservationIgnored private var onCapture: ((CaptureMode) -> Void)?

    init() {
        for action in ShortcutAction.allCases {
            let saved = UserDefaults.standard.string(forKey: action.preferenceKey)
            choices[action] = saved.flatMap { Self.keys.contains($0) ? $0 : nil } ?? action.defaultKey
        }
    }

    func key(for action: ShortcutAction) -> String { choices[action] ?? action.defaultKey }
    func hint(for action: ShortcutAction) -> String { "⌥⇧" + key(for: action) }

    func start(_ onCapture: @escaping (CaptureMode) -> Void) {
        guard eventHandler == nil else { return }
        self.onCapture = onCapture
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey
            )
            guard status == noErr, hotKey.signature == captureAirSignature,
                  let action = ShortcutAction(rawValue: hotKey.id & 0xFF) else { return OSStatus(eventNotHandledErr) }
            let shortcuts = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in shortcuts.onCapture?(action.mode) }
            return noErr
        }, 1, &eventSpec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)

        for action in ShortcutAction.allCases {
            if status == noErr, let registration = register(action, key: key(for: action)) {
                registrations[action] = registration
            } else {
                unavailable.insert(action)
            }
        }
    }

    func change(_ action: ShortcutAction, to key: String) {
        if choices.contains(where: { $0.key != action && $0.value == key }) {
            feedback = "⌥⇧\(key) 已用于另一项截图操作。"
            return
        }
        if key == self.key(for: action), registrations[action] != nil {
            feedback = nil
            return
        }
        guard let registration = register(action, key: key) else {
            feedback = "无法注册 ⌥⇧\(key)，请试试其他按键。"
            return
        }
        if let previous = registrations.updateValue(registration, forKey: action) {
            UnregisterEventHotKey(previous)
        }
        unavailable.remove(action)
        choices[action] = key
        UserDefaults.standard.set(key, forKey: action.preferenceKey)
        feedback = nil
    }

    func stop() {
        registrations.values.forEach { UnregisterEventHotKey($0) }
        registrations.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        onCapture = nil
    }

    private func register(_ action: ShortcutAction, key: String) -> EventHotKeyRef? {
        guard eventHandler != nil, let index = Self.keys.firstIndex(of: key) else { return nil }
        let identifier = EventHotKeyID(signature: captureAirSignature, id: (UInt32(index) << 8) | action.rawValue)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            Self.keyCodes[index], UInt32(optionKey | shiftKey), identifier,
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reference
        )
        return status == noErr ? reference : nil
    }
}
