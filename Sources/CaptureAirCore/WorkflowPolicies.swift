import Foundation

/// Pure state transition logic for crash-safe temporary hiding of macOS Finder desktop icons.
/// Ensures Capture Air never overrides a user who already keeps desktop icons hidden,
/// and always restores the exact prior preference value when recording stops or after a crash.
public struct DesktopIconHideState: Codable, Equatable, Sendable {
    public var hiddenByApp: Bool
    /// Exact previous `com.apple.finder CreateDesktop` value (`nil` means key was unset, i.e. macOS default `true`).
    public var priorCreateDesktop: Bool?

    public init(hiddenByApp: Bool = false, priorCreateDesktop: Bool? = nil) {
        self.hiddenByApp = hiddenByApp
        self.priorCreateDesktop = priorCreateDesktop
    }

    public struct Transition: Equatable, Sendable {
        public let nextState: DesktopIconHideState
        /// `nil` = do not touch Finder; `false` = hide icons; `true` = restore icons; `.removeKey` represented via `removeOverride`.
        public let finderAction: FinderAction

        public enum FinderAction: Equatable, Sendable {
            case noOp
            case setCreateDesktop(Bool)
            case removeCreateDesktopOverride
        }
    }

    /// Computes transition when requesting temporary hide given Finder's current `CreateDesktop` value (`nil` = default visible).
    public func requestingHide(currentFinderCreateDesktop: Bool?) -> Transition {
        if hiddenByApp {
            return Transition(nextState: self, finderAction: .noOp)
        }
        // If the user already explicitly hid desktop icons, respect that and do not claim ownership.
        if currentFinderCreateDesktop == false {
            return Transition(nextState: self, finderAction: .noOp)
        }
        let next = DesktopIconHideState(hiddenByApp: true, priorCreateDesktop: currentFinderCreateDesktop)
        return Transition(nextState: next, finderAction: .setCreateDesktop(false))
    }

    /// Computes transition when restoring desktop icons previously hidden by Capture Air.
    public func requestingRestore() -> Transition {
        guard hiddenByApp else {
            return Transition(nextState: self, finderAction: .noOp)
        }
        let cleared = DesktopIconHideState(hiddenByApp: false, priorCreateDesktop: nil)
        if let prior = priorCreateDesktop {
            return Transition(nextState: cleared, finderAction: .setCreateDesktop(prior))
        }
        return Transition(nextState: cleared, finderAction: .removeCreateDesktopOverride)
    }
}

/// Pure bounded vertical stack policy for CleanShot X-style floating capture overlay cards.
public struct QuickOverlayStackPolicy<ID: Hashable & Sendable>: Sendable {
    public let maxCount: Int
    public private(set) var ids: [ID] = []

    public init(maxCount: Int = 4) {
        self.maxCount = max(1, maxCount)
    }

    /// Pushes a new card at index 0 (bottom-most / newest) and returns any evicted oldest IDs.
    @discardableResult
    public mutating func push(_ id: ID) -> [ID] {
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
        var evicted: [ID] = []
        while ids.count > maxCount {
            if let last = ids.popLast() {
                evicted.append(last)
            }
        }
        return evicted
    }

    @discardableResult
    public mutating func remove(_ id: ID) -> Bool {
        let before = ids.count
        ids.removeAll { $0 == id }
        return ids.count != before
    }

    public mutating func removeAll() {
        ids.removeAll()
    }
}

/// Privacy-safe keystroke badge formatter for screen recording overlays.
/// Emits keycap tokens ONLY for modifier combos (⌘ / ⌥ / ⌃) and explicit action keys
/// (Esc, Return, Tab, Delete, arrows, F1–F12) so passwords and regular typing never leak.
public enum KeystrokeFormatter {
    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 0)
        public static let option  = Modifiers(rawValue: 1 << 1)
        public static let control = Modifiers(rawValue: 1 << 2)
        public static let shift   = Modifiers(rawValue: 1 << 3)
    }

    public static func formatTokens(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifiers: Modifiers
    ) -> [String]? {
        let special = specialKeyLabel(for: keyCode)
        let hasPrimaryModifier = modifiers.contains(.command) || modifiers.contains(.option) || modifiers.contains(.control)
        guard hasPrimaryModifier || special != nil else {
            return nil
        }

        let keyLabel: String
        if let special {
            keyLabel = special
        } else if let chars = charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !chars.isEmpty {
            keyLabel = chars.uppercased()
        } else {
            return nil
        }

        var tokens: [String] = []
        if modifiers.contains(.control) { tokens.append("⌃") }
        if modifiers.contains(.option)  { tokens.append("⌥") }
        if modifiers.contains(.shift)   { tokens.append("⇧") }
        if modifiers.contains(.command) { tokens.append("⌘") }
        tokens.append(keyLabel)
        return tokens
    }

    private static func specialKeyLabel(for keyCode: UInt16) -> String? {
        switch keyCode {
        case 36, 76: return "↩"
        case 48: return "⇥"
        case 49: return "Space"
        case 51: return "⌫"
        case 53: return "Esc"
        case 117: return "⌦"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99:  return "F3"
        case 118: return "F4"
        case 96:  return "F5"
        case 97:  return "F6"
        case 98:  return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        default: return nil
        }
    }
}
