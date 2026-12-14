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
    final class DisplayEntry {
        let snapshot: ScreenCapture.Snapshot
        let panel: CapturePanel
        let canvas: CaptureCanvas

        init(snapshot: ScreenCapture.Snapshot, panel: CapturePanel, canvas: CaptureCanvas) {
            self.snapshot = snapshot
            self.panel = panel
            self.canvas = canvas
        }
    }

    let entries: [DisplayEntry]
    let previousApp: NSRunningApplication?
    var savePanel: NSSavePanel?
    var onCrossDisplaySelection: ((CGRect, Bool, Bool) -> Bool)?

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
        connectDisplays()
    }

    private func connectDisplays() {
        for entry in entries {
            let canvas = entry.canvas
            canvas.displaySync = CaptureCanvasDisplaySync(
                onGlobalSelectionChanged: { [weak self, weak canvas] globalRect in
                    guard let self, let canvas else { return }
                    for other in entries where other.canvas !== canvas {
                        other.canvas.setExternalGlobalSelection(globalRect)
                    }
                },
                onGlobalSelectionFinished: { [weak self] globalRect, isOCR, isSilentOCR in
                    guard let self else { return false }
                    for entry in entries {
                        entry.canvas.setExternalGlobalSelection(nil)
                    }
                    let hitCount = entries.reduce(0) { count, entry in
                        let intersection = entry.snapshot.screenFrame.intersection(globalRect)
                        return count + (intersection.width >= 2 && intersection.height >= 2 ? 1 : 0)
                    }
                    guard hitCount >= 2 else { return false }
                    return onCrossDisplaySelection?(globalRect, isOCR, isSilentOCR) ?? false
                },
                onSingleScreenEditingBegan: { [weak self, weak entry] in
                    guard let self, let entry else { return }
                    for other in entries where other !== entry {
                        other.canvas.setExternalGlobalSelection(nil)
                    }
                    makeKey(entry: entry)
                },
                onModeSynced: { [weak self, weak canvas] action in
                    guard let self, let canvas else { return }
                    for other in entries where other.canvas !== canvas {
                        other.canvas.applySyncedMode(action)
                    }
                }
            )
        }
    }

    func present(focusing target: DisplayEntry? = nil) {
        let focused = target ?? primary
        for entry in entries where entry !== focused {
            entry.panel.orderFrontRegardless()
        }
        focused.panel.orderFrontRegardless()
        NSApp.activate()
        makeKey(entry: focused)
    }

    private func makeKey(entry: DisplayEntry) {
        entry.panel.makeKeyAndOrderFront(nil)
        entry.panel.makeFirstResponder(entry.canvas)
    }

    func orderOutAll() {
        for entry in entries {
            entry.panel.orderOut(nil)
        }
    }
}
