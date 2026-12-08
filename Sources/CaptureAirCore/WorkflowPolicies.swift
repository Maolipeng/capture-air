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
