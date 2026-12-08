import AppKit

extension NSScreen {
    @MainActor static var captureMouseScreen: NSScreen? {
        screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? main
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
