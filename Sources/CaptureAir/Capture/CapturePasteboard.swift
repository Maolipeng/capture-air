import AppKit
import CaptureAirCore

@MainActor
struct CapturePasteboard {
    let clipboardMonitor: ClipboardMonitor?
    var changeCount: Int { NSPasteboard.general.changeCount }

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

    func copyTextToClipboard(_ text: String) throws {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        guard clipboard.writeObjects([item]) else { throw CaptureError.unableToCopy }
        clipboardMonitor?.ignoreCurrentChangeCount()
    }
}
