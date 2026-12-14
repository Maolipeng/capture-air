import AppKit
import CaptureAirCore

extension NSScreen {
    @MainActor static var captureMouseScreen: NSScreen? {
        screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? main
    }

    @MainActor static func captureScreen(preferred id: CGDirectDisplayID?) -> NSScreen? {
        if let id, let matching = screens.first(where: { ScreenCapture.displayID(for: $0) == id }) { return matching }
        return captureMouseScreen
    }
}

enum CapturePanelPlacement {
    static func clamped(_ frame: CGRect, to area: CGRect, margin: CGFloat = 10) -> CGRect {
        let x = max(area.minX + margin, min(frame.minX, area.maxX - frame.width - margin))
        let y = max(area.minY + margin, min(frame.minY, area.maxY - frame.height - margin))
        return CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
    }
}

struct CaptureDisplayLayout: Equatable {
    struct Screen: Equatable {
        let id: CGDirectDisplayID?
        let frame: CGRect
        let visibleFrame: CGRect
        let scale: CGFloat
    }

    let screens: [Screen]

    @MainActor static var current: Self {
        Self(screens: NSScreen.screens.map { screen in
            Screen(id: ScreenCapture.displayID(for: screen), frame: screen.frame,
                   visibleFrame: screen.visibleFrame, scale: screen.backingScaleFactor)
        })
    }

    func sharesCaptureGeometry(with other: Self) -> Bool {
        screens.count == other.screens.count && zip(screens, other.screens).allSatisfy { first, second in
            first.id == second.id && first.frame == second.frame && first.scale == second.scale
        }
    }
}

struct CaptureRegion {
    let rect: CGRect
    let pixelSize: CGSize

    init(_ region: CGRect, snapshot: ScreenCapture.Snapshot) {
        let scaleX = CGFloat(snapshot.image.width) / snapshot.screenFrame.width
        let scaleY = CGFloat(snapshot.image.height) / snapshot.screenFrame.height
        let pixels = CGRect(
            x: region.minX * scaleX, y: region.minY * scaleY,
            width: region.width * scaleX, height: region.height * scaleY
        ).integral
        rect = CGRect(
            x: pixels.minX / scaleX, y: pixels.minY / scaleY,
            width: pixels.width / scaleX, height: pixels.height / scaleY
        )
        pixelSize = pixels.size
    }
}
