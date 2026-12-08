import AppKit
import CaptureAirCore

@MainActor
struct CapturePasteboard {
    let clipboardMonitor: ClipboardMonitor?

    func copyImageToClipboard(_ image: CGImage) throws {
        try copyPNGToClipboard(ImageDocument.pngData(image))
    }

    func copyPNGToClipboard(_ png: Data) throws {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        guard clipboard.writeObjects([item]) else { throw CaptureError.unableToCopy }
        clipboardMonitor?.ignoreCurrentChangeCount()
    }

    func copyTextToClipboard(_ text: String) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.writeObjects([item])
        clipboardMonitor?.ignoreCurrentChangeCount()
    }
}
