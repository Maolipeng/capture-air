import CaptureAirCore
import SwiftUI

struct ImageEditorView: View {
    @Bindable var model: ImageEditorModel
    var preferences: AppPreferences?
    var onDocumentChanged: (() -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var inspectorButtonFocused: Bool
    @State private var inspectorFocusRequest = 0

    var body: some View {
        VStack(spacing: 0) {
            ImageEditorToolbarView(model: model, inspectorButtonFocused: $inspectorButtonFocused, onToggleInspector: toggleInspector)
            Divider()
            HSplitView {
                ZStack(alignment: .bottom) {
                    ScrollableEditorCanvas(
                        model: model,
                        documentVersion: model.document.version,
                        zoom: model.zoom,
                        zoomMode: model.zoomMode,
                        isCropping: model.isCropping,
                        cropRevealRequestID: model.cropRevealRequestID,
                        showOriginalPreview: model.showOriginalPreview,
                        selectedLayerID: model.selectedLayerID,
                        pendingSuggestionCount: model.pendingSuggestions.count
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if model.showOriginalPreview {
                        Text(L10n.t("原图预览 · 再次点击对比按钮或松开恢复编辑画面", "Original Preview · Click compare again to return to edited view"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.68), in: Capsule())
                            .padding(.bottom, model.pendingSuggestions.isEmpty ? 16 : 64)
                    }

                    if !model.isCropping, !model.pendingSuggestions.isEmpty {
                        smartRedactionBar
                            .padding(.bottom, 16)
                    }
                }
                .frame(minWidth: 520)

                if model.showInspector {
                    ImageEditorInspectorView(model: model, preferences: preferences,
                                             focusRequest: inspectorFocusRequest, onClose: toggleInspector)
                        .disabled(model.isCropping)
                        .airWorkspaceRail(backing: AirGlassRuntime.shared.isLiquidGlassActive
                            ? AirTheme.readableGlassBacking(scheme, increased: contrast == .increased) : .clear)
                        .padding(8)
                        .frame(width: 296)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            Divider()
            ExportJobBar(job: model.exportJob)
            ImageEditorStatusBarView(model: model)
        }
        .airWorkspace()
        .onChange(of: model.document.version) { _, _ in
            model.reconcileSelection()
            onDocumentChanged?()
        }
        .onDisappear { model.exportJob.cancel() }
        .sheet(isPresented: $model.showFeedbackSheet) {
            FeedbackBundleSheet(model: model)
        }
        .sheet(isPresented: $model.showDiffSheet) {
            ScreenshotDiffSheet(model: model)
        }
    }

    private func toggleInspector() {
        withAnimation(reduceMotion ? nil : AirTheme.smoothSpring) { model.showInspector.toggle() }
        if model.showInspector { inspectorFocusRequest += 1 }
        else { DispatchQueue.main.async { inspectorButtonFocused = true } }
    }

    private var smartRedactionBar: some View {
        AirFloatingChrome(cornerRadius: 24, padding: 10) {
            HStack(spacing: 10) {
                Image(systemName: "eye.slash.fill").foregroundStyle(.orange)
                Text(L10n.t("检测到 \(model.pendingSuggestions.count) 处敏感信息（已选 \(model.pendingSuggestions.filter(\.selected).count) 处）", "Found \(model.pendingSuggestions.count) sensitive items (\(model.pendingSuggestions.filter(\.selected).count) selected)"))
                    .font(.callout.weight(.medium))
                Button {
                    model.pendingSuggestions.removeAll()
                } label: {
                    Label(L10n.t("取消", "Cancel"), systemImage: "xmark")
                        .foregroundStyle(AirTheme.cancelInk(scheme))
                }
                .controlSize(.small)
                AirPrimaryCTA(title: L10n.t("一键遮盖", "Redact"), icon: "checkmark", height: 26, compact: true, tone: .confirm) {
                    model.applyPendingRedactions()
                }
            }
            .padding(.horizontal, 6)
        }
    }
}
