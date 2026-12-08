import AppKit
import CaptureAirCore

@MainActor
final class CaptureRedactionReview {
    private(set) var suggestions: [RedactionSuggestion] = []
    private var task: Task<Void, Never>?
    private let toolbar: ToolbarState

    init(toolbar: ToolbarState) { self.toolbar = toolbar }

    func start(
        document: ImageDocument, cropPixels: CGRect, show: @escaping (String) -> Void,
        revealSuggestions: @escaping () -> Void
    ) {
        guard task == nil else { return }
        var snapshot = document
        snapshot.setCropRect(cropPixels)
        guard let rendered = try? snapshot.renderForAnalysis() else {
            show(L10n.t("无法分析当前区域。", "Couldn't analyze the selected area."))
            return
        }

        toolbar.isAnalyzing = true
        show(L10n.t("正在本地检测敏感信息…", "Detecting sensitive info on-device…"))
        task = Task { @MainActor [weak self] in
            let analyzed = await Task.detached(priority: .userInitiated) { try? VisionService.analyze(rendered) }.value
            guard let self, !Task.isCancelled else { return }
            task = nil
            toolbar.isAnalyzing = false
            suggestions = (analyzed?.suggestions ?? []).map { item in
                RedactionSuggestion(
                    id: item.id, kind: item.kind, preview: item.preview,
                    rect: item.rect.offsetBy(dx: cropPixels.minX, dy: cropPixels.minY), selected: true
                )
            }
            if suggestions.isEmpty {
                show(L10n.t("未检测到邮箱、手机号或密钥。", "No emails, phone numbers, or keys detected."))
            } else {
                revealSuggestions()
            }
        }
    }

    func toggleSuggestion(where hit: (RedactionSuggestion) -> Bool) -> Bool {
        guard let index = suggestions.firstIndex(where: hit) else { return false }
        suggestions[index].selected.toggle()
        return true
    }

    func apply(to document: inout ImageDocument) -> Int {
        let chosen = suggestions.filter(\.selected)
        suggestions.removeAll()
        guard !chosen.isEmpty else { return 0 }
        document.mutate { state in
            for item in chosen {
                state.layers.append(AnnotationLayer(shape: .solidRedact(item.rect), color: .black, strokeWidth: 4))
            }
        }
        return chosen.count
    }

    func cancel() {
        task?.cancel()
        task = nil
        suggestions.removeAll()
        toolbar.isAnalyzing = false
    }
}
