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
