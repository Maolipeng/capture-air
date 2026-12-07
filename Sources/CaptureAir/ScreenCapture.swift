import AppKit
import CaptureAirCore
import ScreenCaptureKit

enum CaptureMode {
    case region
    case scrolling
    case window
    case fullScreen
    case colorPicker
    case measure
    case silentOCR
    case recordRegion
    case recordFullScreen
    case recordGIF
    case mirrorRegion
    case mirrorWindow
}

struct WindowTarget {
    let window: SCWindow
    let rect: CGRect

    var name: String {
        let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title, !title.isEmpty { return title }
        return window.owningApplication?.applicationName ?? "窗口"
    }

    var appName: String? { window.owningApplication?.applicationName }
}

@MainActor
enum ScreenCapture {
    struct Snapshot {
        let displayID: CGDirectDisplayID
        let displayUUID: String?
        let scaleFactor: CGFloat
        let screenFrame: CGRect
        let topSafeInset: CGFloat
        let image: CGImage
        let windows: [WindowTarget]
        let displayFilter: SCContentFilter
    }

    static func displayUUID(for displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func snapshot(on screen: NSScreen, includeWindows: Bool) async throws -> Snapshot {
        guard let displayID = displayID(for: screen) else {
            throw CaptureError.displayUnavailable
        }

        let screenFrame = screen.frame
        let displayBounds = CGDisplayBounds(displayID)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayUnavailable
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let image = try await capture(filter, fallbackSize: screenFrame.size)
        let targets = includeWindows ? windowTargets(content.windows, displayBounds: displayBounds, ownPID: ownPID) : []
        let scale = max(1, screen.backingScaleFactor)
        let menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        let hasNotch = screen.safeAreaInsets.top > 0 || screen.auxiliaryTopLeftArea != nil
        let topSafeInset = hasNotch ? max(screen.safeAreaInsets.top, menuBarHeight) : 0
        return Snapshot(
            displayID: displayID,
            displayUUID: displayUUID(for: displayID),
            scaleFactor: scale,
            screenFrame: screenFrame,
            topSafeInset: topSafeInset,
            image: image,
            windows: targets,
            displayFilter: filter
        )
    }

    /// Captures all connected displays in parallel using a single SCShareableContent lookup.
    /// The display matching `preferredScreen` is ordered first.
    static func snapshotAllDisplays(preferredScreen: NSScreen?, includeWindows: Bool) async throws -> [Snapshot] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { throw CaptureError.displayUnavailable }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        let preferredID = preferredScreen.flatMap { displayID(for: $0) }

        struct ScreenMeta: Sendable {
            let orderIndex: Int
            let displayID: CGDirectDisplayID
            let displayUUID: String?
            let scaleFactor: CGFloat
            let screenFrame: CGRect
            let topSafeInset: CGFloat
            let displayBounds: CGRect
        }

        let orderedScreens = screens.sorted { a, b in
            let idA = displayID(for: a)
            let idB = displayID(for: b)
            if idA == preferredID { return true }
            if idB == preferredID { return false }
            return a.frame.minX < b.frame.minX
        }

        var entries: [(meta: ScreenMeta, display: SCDisplay, filter: SCContentFilter, targets: [WindowTarget])] = []
        for (idx, screen) in orderedScreens.enumerated() {
            guard let id = displayID(for: screen),
                  let scDisplay = content.displays.first(where: { $0.displayID == id }) else { continue }
            let screenFrame = screen.frame
            let displayBounds = CGDisplayBounds(id)
            let filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
            let targets = includeWindows ? windowTargets(content.windows, displayBounds: displayBounds, ownPID: ownPID) : []
            let scale = max(1, screen.backingScaleFactor)
            let menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
            let hasNotch = screen.safeAreaInsets.top > 0 || screen.auxiliaryTopLeftArea != nil
            let topSafeInset = hasNotch ? max(screen.safeAreaInsets.top, menuBarHeight) : 0
            let meta = ScreenMeta(
                orderIndex: idx,
                displayID: id,
                displayUUID: displayUUID(for: id),
                scaleFactor: scale,
                screenFrame: screenFrame,
                topSafeInset: topSafeInset,
                displayBounds: displayBounds
            )
            entries.append((meta, scDisplay, filter, targets))
        }

        guard !entries.isEmpty else { throw CaptureError.displayUnavailable }

        var results: [(Int, Snapshot)] = []
        results.reserveCapacity(entries.count)
        for entry in entries {
            let image = try await capture(entry.filter, fallbackSize: entry.meta.screenFrame.size)
            let snap = Snapshot(
                displayID: entry.meta.displayID,
                displayUUID: entry.meta.displayUUID,
                scaleFactor: entry.meta.scaleFactor,
                screenFrame: entry.meta.screenFrame,
                topSafeInset: entry.meta.topSafeInset,
                image: image,
                windows: entry.targets,
                displayFilter: entry.filter
            )
            results.append((entry.meta.orderIndex, snap))
        }
        return results.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Builds a fresh filter excluding Capture Air's own visible panels (border, controls),
    /// while optionally keeping specific transparent overlay windows (such as mouse trail / click ripples)
    /// visible inside the captured video stream.
    static func freshDisplayFilter(
        for displayID: CGDirectDisplayID,
        exceptingWindowIDs: Set<CGWindowID> = []
    ) async throws -> SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayUnavailable
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
        let excepted = exceptingWindowIDs.isEmpty
            ? []
            : ownWindows.filter { exceptingWindowIDs.contains($0.windowID) }
        if !ownApps.isEmpty {
            return SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: excepted)
        }
        let excluded = ownWindows.filter { !exceptingWindowIDs.contains($0.windowID) }
        return SCContentFilter(display: display, excludingWindows: excluded)
    }

    static func captureWindow(_ target: WindowTarget) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: target.window)
        return try await capture(filter, fallbackSize: target.window.frame.size, window: true)
    }

    private static func capture(_ filter: SCContentFilter, fallbackSize: CGSize, window: Bool = false) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        let size = filter.contentRect.isEmpty ? fallbackSize : filter.contentRect.size
        let scale = max(1, CGFloat(filter.pointPixelScale))
        configuration.width = max(1, Int((size.width * scale).rounded()))
        configuration.height = max(1, Int((size.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = window
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private static func windowTargets(_ windows: [SCWindow], displayBounds: CGRect, ownPID: pid_t) -> [WindowTarget] {
        let capturable = windows.filter {
            $0.windowLayer == 0 && $0.owningApplication != nil && $0.owningApplication?.processID != ownPID
        }
        let byID = Dictionary(capturable.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let descriptions = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]

        var visibleOrder: [UInt32] = []
        if let descriptions {
            for info in descriptions {
                if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                    continue
                }
                if let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value {
                    visibleOrder.append(num)
                }
            }
        }
        let ordered = visibleOrder.isEmpty ? capturable : visibleOrder.compactMap { byID[$0] }

        return ordered.compactMap { window in
            let visible = window.frame.intersection(displayBounds)
            guard !visible.isNull, visible.width >= 6, visible.height >= 6 else { return nil }
            return WindowTarget(window: window, rect: visible.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY))
        }
    }
}
