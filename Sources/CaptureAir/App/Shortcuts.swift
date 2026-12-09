import AppKit
import CaptureAirCore
import Carbon
import Observation

enum ShortcutAction: UInt32, CaseIterable {
    case region = 1
    case window = 2
    case scrolling = 3
    case silentOCR = 4
    case clipboardPanel = 5
    case pinClipboard = 6
    case whiteboard = 7
    case reuseLastSelection = 8

    var title: String {
        switch self {
        case .region: L10n.t("区域截图", "Capture Area")
        case .window: L10n.t("窗口截图", "Capture Window")
        case .scrolling: L10n.t("滚动长截图", "Scrolling Capture")
        case .silentOCR: L10n.t("静默 OCR 框选即复制", "Silent OCR (Copy Text)")
        case .clipboardPanel: L10n.t("剪贴板悬浮窗", "Clipboard Panel")
        case .pinClipboard: L10n.t("剪贴板图片一键贴图", "Pin Clipboard Image")
        case .whiteboard: L10n.t("演示画板开关 / 切回绘制", "Toggle Screen Whiteboard")
        case .reuseLastSelection: L10n.t("重用上次选区截图", "Reuse Last Selection")
        }
    }

    var defaultKey: String {
        switch self {
        case .region: "A"
        case .window: "W"
        case .scrolling: "L"
        case .silentOCR: "O"
        case .clipboardPanel: "V"
        case .pinClipboard: "P"
        case .whiteboard: "D"
        case .reuseLastSelection: "R"
        }
    }

    var preferenceKey: String {
        switch self {
        case .region: "regionShortcut"
        case .window: "windowShortcut"
        case .scrolling: "scrollingShortcut"
        case .silentOCR: "silentOCRShortcut"
        case .clipboardPanel: "clipboardPanelShortcut"
        case .pinClipboard: "pinClipboardShortcut"
        case .whiteboard: "whiteboardShortcut"
        case .reuseLastSelection: "reuseLastSelectionShortcut"
        }
    }

    var mode: CaptureMode? {
        switch self {
        case .region: .region
        case .window: .window
        case .scrolling: .scrolling
        case .silentOCR: .silentOCR
        case .clipboardPanel, .pinClipboard, .whiteboard, .reuseLastSelection: nil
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
    @ObservationIgnored private var onAction: ((ShortcutAction) -> Void)?

    init() {
        for action in ShortcutAction.allCases {
            let saved = UserDefaults.standard.string(forKey: action.preferenceKey)
            choices[action] = saved.flatMap { Self.keys.contains($0) ? $0 : nil } ?? action.defaultKey
        }
    }

    func key(for action: ShortcutAction) -> String { choices[action] ?? action.defaultKey }
    func hint(for action: ShortcutAction) -> String { "⌥⇧" + key(for: action) }

    func start(_ onAction: @escaping (ShortcutAction) -> Void) {
        guard eventHandler == nil else { return }
        self.onAction = onAction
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
            Task { @MainActor in shortcuts.onAction?(action) }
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
            feedback = L10n.t("⌥⇧\(key) 已用于另一项截图操作。", "⌥⇧\(key) is already assigned to another action.")
            return
        }
        if key == self.key(for: action), registrations[action] != nil {
            feedback = nil
            return
        }
        guard let registration = register(action, key: key) else {
            feedback = L10n.t("无法注册 ⌥⇧\(key)，请试试其他按键。", "Couldn't register ⌥⇧\(key). Please try another key.")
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
        onAction = nil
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
