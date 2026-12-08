import AppKit
import CaptureAirCore

@MainActor
final class CapturePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if (contentView as? CaptureCanvas)?.handleCommand(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class CaptureSession {
    struct DisplayEntry {
        let snapshot: ScreenCapture.Snapshot
        let panel: CapturePanel
        let canvas: CaptureCanvas
    }

    let entries: [DisplayEntry]
    let previousApp: NSRunningApplication?
    var savePanel: NSSavePanel?

    var primary: DisplayEntry { entries[0] }
    var snapshot: ScreenCapture.Snapshot { primary.snapshot }
    var panel: CapturePanel { primary.panel }
    var canvas: CaptureCanvas { primary.canvas }

    init(
        snapshots: [ScreenCapture.Snapshot],
        mode: CaptureMode,
        previousApp: NSRunningApplication?,
        defaultScale: ExportScale,
        colorFormat: ColorCopyFormat,
        initialSelection: CGRect?,
        showModeDock: Bool,
        modeDockPosition: CaptureModeDockPosition,
        visibleModeDockTabs: [QuickCaptureTab],
        initialModeDockOriginRatio: CGPoint?,
        activeProjectKitBadge: String?
    ) {
        precondition(!snapshots.isEmpty, "CaptureSession requires at least one display snapshot")
        self.previousApp = previousApp
        let appName = previousApp?.localizedName
        let appVersion = previousApp?.bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
        let captureBounds = snapshots.reduce(CGRect.null) { $0.union($1.screenFrame) }
        let windowEdges = snapshots.flatMap { snapshot in
            snapshot.windows.map { target in
                CGRect(x: snapshot.screenFrame.minX + target.rect.minX,
                       y: snapshot.screenFrame.maxY - target.rect.maxY,
                       width: target.rect.width, height: target.rect.height)
            }
        }

        self.entries = snapshots.enumerated().map { index, snap in
            let isPrimary = (index == 0)
            let canvas = CaptureCanvas(
                snapshot: snap,
                mode: mode,
                sourceAppName: appName,
                sourceAppVersion: appVersion,
                defaultScale: defaultScale,
                colorFormat: colorFormat,
                captureBounds: captureBounds,
                windowEdges: windowEdges,
                initialSelection: isPrimary ? initialSelection : nil,
                showModeDock: isPrimary && showModeDock,
                modeDockPosition: modeDockPosition,
                visibleModeDockTabs: visibleModeDockTabs,
                initialModeDockOriginRatio: isPrimary ? initialModeDockOriginRatio : nil,
                activeProjectKitBadge: activeProjectKitBadge
            )
            let panel = CapturePanel(
                contentRect: snap.screenFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.hasShadow = false
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.acceptsMouseMovedEvents = true
            panel.contentView = canvas
            panel.setFrame(snap.screenFrame, display: true)
            return DisplayEntry(snapshot: snap, panel: panel, canvas: canvas)
        }
    }

    func present() {
        for entry in entries.dropFirst() {
            entry.panel.orderFrontRegardless()
        }
        primary.panel.orderFrontRegardless()
        NSApp.activate()
        primary.panel.makeKeyAndOrderFront(nil)
        primary.panel.makeFirstResponder(primary.canvas)
    }

    func makeKey(entry: DisplayEntry) {
        entry.panel.makeKeyAndOrderFront(nil)
        entry.panel.makeFirstResponder(entry.canvas)
    }

    func orderOutAll() {
        for entry in entries {
            entry.panel.orderOut(nil)
        }
    }
}
