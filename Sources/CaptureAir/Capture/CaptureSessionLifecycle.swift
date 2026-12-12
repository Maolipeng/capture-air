import AppKit
import CaptureAirCore
import Observation

@MainActor
@Observable
final class CaptureSessionLifecycle {
    private(set) var isActive = false
    @ObservationIgnored private(set) var session: CaptureSession?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var requestedPermission = false

    private let preferences: AppPreferences
    private let feedback: CaptureFeedback

    init(preferences: AppPreferences, feedback: CaptureFeedback) {
        self.preferences = preferences
        self.feedback = feedback
    }

    func start(
        _ mode: CaptureMode, initialSelection: CGRect?, preferredScreen: NSScreen? = nil, recording: RecordingCaptureWorkflow,
        kitBadge: @escaping () -> String?, onSessionReady: @escaping (CaptureSession) -> Void
    ) {
        guard !isActive, let screen = preferredScreen ?? NSScreen.captureMouseScreen else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        let reuseArea = initialSelection != nil && (mode == .recordRegion || mode == .recordGIF)
        let needsRecordingSetup = mode == .recordFullScreen || reuseArea
        isActive = true
        let includeCursor = preferences.captureIncludeCursor

        request = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { request = nil }
            }
            guard checkPermission(), !Task.isCancelled else {
                if !Task.isCancelled { isActive = false }
                return
            }

            do {
                if needsRecordingSetup {
                    let snapshot = try await ScreenCapture.snapshot(on: screen, includeWindows: false, includeCursor: includeCursor)
                    try Task.checkCancellation()
                    let bounds = CGRect(origin: .zero, size: snapshot.screenFrame.size)
                    let region = initialSelection?.intersection(bounds) ?? bounds
                    isActive = false
                    guard region.width >= 64, region.height >= 64 else {
                        feedback.showToast(L10n.t("上次选区已超出显示范围或小于 64 × 64 点，请重新框选。", "The last area is outside the display or smaller than 64 × 64 pt. Select a new area."))
                        return
                    }
                    recording.presentRegionSetup(
                        snapshot: snapshot, region: region, format: mode == .recordGIF ? .gif : .mp4,
                        previousApp: previousApp
                    )
                } else {
                    let snapshots = try await ScreenCapture.snapshotAllDisplays(preferredScreen: screen, includeWindows: true, includeCursor: includeCursor)
                    try Task.checkCancellation()
                    if preferredScreen != nil, let initialSelection {
                        guard let primary = snapshots.first,
                              primary.displayID == ScreenCapture.displayID(for: screen),
                              CGRect(origin: .zero, size: primary.screenFrame.size).contains(initialSelection) else {
                            isActive = false
                            feedback.showToast(L10n.t("原显示器已变更，无法复用此选区。", "This area can no longer be reused on the original display."))
                            return
                        }
                    }
                    let overlay = CaptureSession(
                        snapshots: snapshots, mode: mode, previousApp: previousApp,
                        defaultScale: preferences.copyScale, colorFormat: preferences.colorFormat,
                        initialSelection: initialSelection, showModeDock: preferences.showCaptureModeDock,
                        modeDockPosition: preferences.captureModeDockPosition, visibleModeDockTabs: preferences.visibleCaptureModeTabs,
                        initialModeDockOriginRatio: preferences.captureModeDockRememberDrag ? preferences.captureModeDockCustomOriginRatio : nil,
                        activeProjectKitBadge: kitBadge()
                    )
                    session = overlay
                    onSessionReady(overlay)
                    overlay.present()
                }
            } catch {
                guard !Task.isCancelled else { return }
                isActive = false
                let title = needsRecordingSetup
                    ? L10n.t("无法准备录屏", "Couldn't Prepare Recording")
                    : L10n.t("无法截图", "Couldn't Capture Screen")
                CaptureFeedback.showAlert(title, error.localizedDescription)
            }
        }
    }

    func cancelRequest() {
        request?.cancel()
        request = nil
    }

    func close(restorePreviousApp: Bool) {
        cancelRequest()
        let current = session
        session = nil
        isActive = false
        current?.savePanel?.cancel(nil)
        current?.orderOutAll()
        ImageDocument.clearEffectCache()
        if restorePreviousApp && NSApp.isActive {
            current?.previousApp?.activate()
        }
    }

    static func openPermissionSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    private func checkPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !requestedPermission {
            requestedPermission = true
            if CGRequestScreenCaptureAccess() { return true }
            feedback.showToast(L10n.t("请在系统弹窗中允许「拾屏」屏幕录制权限", "Allow Screen Recording for Capture Air in the system prompt"))
            return false
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("拾屏需要屏幕录制权限", "Capture Air Needs Screen Recording Access")
        alert.informativeText = L10n.t("请在系统设置的「隐私与安全性」中允许拾屏录制屏幕。授权后重新发起截图，若系统提示退出，请重新打开拾屏。", "Enable Capture Air in System Settings > Privacy & Security > Screen Recording, then relaunch if macOS prompts you.")
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        if AirTheme.runAlert(alert) == .alertFirstButtonReturn { Self.openPermissionSettings() }
        return false
    }
}
