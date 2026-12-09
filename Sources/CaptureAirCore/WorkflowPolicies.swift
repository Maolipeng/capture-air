import CoreGraphics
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

/// Four-way pixel distances from a cursor point to the nearest visual edges (Shottr-style auto-spacing).
public struct CrosshairSpacing: Equatable, Sendable {
    public let origin: CGPoint
    public let left: Int
    public let right: Int
    public let top: Int
    public let bottom: Int

    public init(origin: CGPoint, left: Int, right: Int, top: Int, bottom: Int) {
        self.origin = origin
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }

    public var horizontalSpan: Int { left + right }
    public var verticalSpan: Int { top + bottom }

    public var formattedCopyString: String {
        L10n.t(
            "宽 \(horizontalSpan) px（左 \(left) + 右 \(right)）· 高 \(verticalSpan) px（上 \(top) + 下 \(bottom)）",
            "W \(horizontalSpan) px (L \(left) + R \(right)) · H \(verticalSpan) px (T \(top) + B \(bottom))"
        )
    }
}

/// Zero-allocation fast edge raycaster along cardinal axes for instant pixel-spacing inspection.
public enum PixelSpacingScanner {
    /// Scans left, right, up, and down from `pixelPoint` (top-left origin) until a pixel's max channel
    /// difference from the seed pixel exceeds `edgeTolerance`.
    public static func measureCrosshair(
        in image: CGImage,
        at pixelPoint: CGPoint,
        edgeTolerance: Int = 22,
        maxScanDistance: Int = 2400
    ) -> CrosshairSpacing? {
        let width = image.width
        let height = image.height
        guard width >= 2, height >= 2 else { return nil }

        let px = Int(pixelPoint.x.rounded(.down))
        let py = Int(pixelPoint.y.rounded(.down))
        guard px >= 0, px < width, py >= 0, py < height else { return nil }

        let bpc = image.bitsPerComponent
        let bpp = image.bitsPerPixel
        let bytesPerPixel = bpp / 8
        let bytesPerRow = image.bytesPerRow
        guard bpc == 8,
              (bytesPerPixel == 4 || bytesPerPixel == 3),
              bytesPerRow >= width * bytesPerPixel,
              let data = image.dataProvider?.data,
              CFDataGetLength(data) >= height * bytesPerRow,
              let ptr = CFDataGetBytePtr(data) else {
            return nil
        }

        let seedOffset = py * bytesPerRow + px * bytesPerPixel
        let s0 = Int(ptr[seedOffset])
        let s1 = Int(ptr[seedOffset + 1])
        let s2 = Int(ptr[seedOffset + 2])
        let s3 = bytesPerPixel == 4 ? Int(ptr[seedOffset + 3]) : 255
        let tol = max(1, edgeTolerance)

        @inline(__always)
        func isEdge(x: Int, y: Int) -> Bool {
            let off = y * bytesPerRow + x * bytesPerPixel
            if abs(Int(ptr[off]) - s0) > tol { return true }
            if abs(Int(ptr[off + 1]) - s1) > tol { return true }
            if abs(Int(ptr[off + 2]) - s2) > tol { return true }
            if bytesPerPixel == 4 && abs(Int(ptr[off + 3]) - s3) > tol { return true }
            return false
        }

        let minX = max(0, px - maxScanDistance)
        var leftDist = px - minX
        if px > minX {
            var x = px - 1
            while x >= minX {
                if isEdge(x: x, y: py) {
                    leftDist = px - x
                    break
                }
                x -= 1
            }
        }

        let maxX = min(width - 1, px + maxScanDistance)
        var rightDist = maxX - px
        if px < maxX {
            var x = px + 1
            while x <= maxX {
                if isEdge(x: x, y: py) {
                    rightDist = x - px
                    break
                }
                x += 1
            }
        }

        let minY = max(0, py - maxScanDistance)
        var topDist = py - minY
        if py > minY {
            var y = py - 1
            while y >= minY {
                if isEdge(x: px, y: y) {
                    topDist = py - y
                    break
                }
                y -= 1
            }
        }

        let maxY = min(height - 1, py + maxScanDistance)
        var bottomDist = maxY - py
        if py < maxY {
            var y = py + 1
            while y <= maxY {
                if isEdge(x: px, y: y) {
                    bottomDist = y - py
                    break
                }
                y += 1
            }
        }

        return CrosshairSpacing(
            origin: CGPoint(x: px, y: py),
            left: leftDist,
            right: rightDist,
            top: topDist,
            bottom: bottomDist
        )
    }
}

/// Pure bounded undo/redo history stack for value-typed canvas and editor states.
public struct ValueHistoryStack<State> {
    public private(set) var current: State
    public let maxDepth: Int
    private var undoStack: [State] = []
    private var redoStack: [State] = []

    public init(initial: State, maxDepth: Int = 60) {
        self.current = initial
        self.maxDepth = max(1, maxDepth)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var redoCount: Int { redoStack.count }

    public mutating func edit(recordUndo: Bool = true, _ change: (inout State) -> Void) {
        if recordUndo {
            undoStack.append(current)
            if undoStack.count > maxDepth { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        change(&current)
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(current)
        current = previous
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(current)
        current = next
        return true
    }
}

extension ValueHistoryStack: Sendable where State: Sendable {}
