import AppKit

enum CaptureKeyboardInput {
    case escape, toggleWindowMode, delete, confirm, toggleColorFormat
    case switchTab(QuickCaptureTab)
    case nudge(dx: CGFloat, dy: CGFloat, resize: Bool)

    init?(_ event: NSEvent) {
        switch event.keyCode {
        case 53: self = .escape
        case 49: self = .toggleWindowMode
        case 51, 117: self = .delete
        case 36, 76: self = .confirm
        case 48: self = .toggleColorFormat
        case 123...126:
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
            let dy: CGFloat = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
            self = .nudge(dx: dx, dy: dy, resize: event.modifierFlags.contains(.option))
        default:
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return nil }
            switch event.charactersIgnoringModifiers {
            case "1": self = .switchTab(.region)
            case "2": self = .switchTab(.scrolling)
            case "3": self = .switchTab(.recordMP4)
            case "4": self = .switchTab(.recordGIF)
            case "5": self = .switchTab(.ocr)
            default: return nil
            }
        }
    }

    static func toolbarAction(for event: NSEvent) -> ToolbarAction? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (modifiers, key) {
        case (.command, "z"): return .undo
        case (.command, "c"): return .output(.copy)
        case (.command, "s"): return .output(.quickSave)
        case (.command, "e"): return .output(.openEditor)
        case (.command, "o"): return .output(.recognizeText)
        case ([.command, .shift], "z"): return .redo
        case ([.command, .shift], "s"): return .output(.saveAs)
        default: return nil
        }
    }
}
