import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class OCRPanelController {
    private var window: NSWindow?
    private let state = OCRPanelState()
    private var currentTask: Task<Void, Never>?

    func presentForImage(_ image: CGImage, onRecognized: ((String) -> Void)? = nil) {
        currentTask?.cancel()
        state.previewImage = image
        state.result = nil
        state.editableText = ""
        state.translatedText = ""
        state.translateStatus = nil
        state.errorMessage = nil
        state.isLoading = true
        state.isTranslating = false
        state.translationRequest = nil
        showWindow(title: L10n.t("识别与翻译", "OCR & Translate"))

        currentTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try VisionService.analyze(image) }
            }.value
            guard let self, !Task.isCancelled else { return }
            switch outcome {
            case .success(let analysis):
                self.state.applyAnalysis(analysis)
                let text = analysis.formattedText(mode: .standard)
                if !text.isEmpty { onRecognized?(text) }
            case .failure(let err):
                self.state.isLoading = false
                self.state.errorMessage = L10n.t("识别失败：\(err.localizedDescription)", "Recognition failed: \(err.localizedDescription)")
            }
        }
    }

    func presentQuickTranslate(initialText: String = "") {
        currentTask?.cancel()
        state.previewImage = nil
        state.result = nil
        state.editableText = initialText
        state.translatedText = ""
        state.translateStatus = nil
        state.errorMessage = nil
        state.isLoading = false
        state.isTranslating = false
        state.translationRequest = nil
        showWindow(title: L10n.t("快捷翻译", "Quick Translate"))
    }

    private func showWindow(title: String) {
        if window == nil {
            let root = OCRAndTranslateView(state: state)
            let win = NSWindow(contentViewController: NSHostingController(rootView: root))
            win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 820, height: 550))
            AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.popup)
            win.center()
            window = win
        }
        window?.title = title
        if let window {
            AirTheme.presentWindow(window, level: AirTheme.WindowPriority.popup)
        }
    }
}
