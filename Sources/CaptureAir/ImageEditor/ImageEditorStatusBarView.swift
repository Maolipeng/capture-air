import CaptureAirCore
import SwiftUI

struct ImageEditorStatusBarView: View {
    @Bindable var model: ImageEditorModel
    @State private var compact = false
    @Namespace private var zoomPillNS
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            let crop = model.document.state.cropRect
            Text("\(Int(crop.width)) × \(Int(crop.height)) px")
                .font(AirType.captionMedium.monospacedDigit())
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(AirTheme.trayFill(scheme), in: Capsule())
            if model.selectedLayerIDs.count > 1 {
                Menu {
                    Button(L10n.t("组合标注", "Group Annotations")) { model.groupSelection() }
                        .disabled(model.selectionUnitCount < 2)
                    Button(L10n.t("取消组合", "Ungroup Annotations")) { model.ungroupSelection() }
                        .disabled(!model.canUngroup)
                    Divider()
                    Button(L10n.t("取消选择", "Deselect")) { model.selectedLayerIDs = [] }
                } label: {
                    let count = model.selectedLayerIDs.count
                    Label(L10n.t("已选 \(count) 项", "\(count) selected"), systemImage: "square.on.square")
                        .font(AirType.captionMedium)
                        .foregroundStyle(AirTheme.glacialBlue)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            } else {
                Text(L10n.t("\(model.document.state.layers.count) 个标注图层", "\(model.document.state.layers.count) layers"))
                    .font(AirType.caption)
                    .foregroundStyle(.secondary)
            }
            if let msg = model.statusMessage {
                Text("·  \(msg)")
                    .font(AirType.captionMedium)
                    .foregroundStyle(AirTheme.glacialBlue)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)

            if let url = model.lastSavedURL {
                let title = L10n.t("在 Finder 中显示", "Show in Finder")
                AirIconButton(icon: "folder", title: title, size: CGSize(width: 26, height: 26)) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }

            if model.hasEditsToCompare {
                AirIconButton(
                    icon: model.showOriginalPreview ? "eye.fill" : "eye",
                    title: model.showOriginalPreview
                        ? L10n.t("恢复显示编辑效果", "Show Edited View")
                        : L10n.t("对比未标注原图", "Compare Original"),
                    isSelected: model.showOriginalPreview,
                    size: CGSize(width: 26, height: 26)
                ) {
                    withAnimation(AirTheme.gentleEase) {
                        model.showOriginalPreview.toggle()
                    }
                }
            }

            zoomControls
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .airToolGroup(scheme, radius: 18)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .airGlassBar(fallback: .bar)
        .onGeometryChange(for: Bool.self, of: { $0.size.width < 700 }) { compact = $0 }
    }

    private var zoomControls: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                zoomModePill(id: "fit", title: L10n.t("适应", "Fit"), active: model.zoomMode == .fitWindow, helpText: L10n.t("完整适应窗口 (⌘0)", "Fit to Window (⌘0)")) {
                    model.setZoomMode(.fitWindow)
                }
                .keyboardShortcut("0", modifiers: .command)

                zoomModePill(id: "width", title: L10n.t("适宽", "Width"), active: model.zoomMode == .fitWidth, helpText: L10n.t("铺满画布宽度，适合长截图阅读 (⌘9)", "Fit to Width for Long Captures (⌘9)")) {
                    model.setZoomMode(.fitWidth)
                }
                .keyboardShortcut("9", modifiers: .command)

                zoomModePill(
                    id: "actual",
                    title: "1:1",
                    active: { if case .custom(let v) = model.zoomMode { return abs(v - 1.0) < 0.01 }; return false }(),
                    helpText: L10n.t("实际逻辑大小 100% (⌘1)", "Actual Size 100% (⌘1)")
                ) {
                    model.setCustomZoom(1.0)
                }
                .keyboardShortcut("1", modifiers: .command)
            }
            .padding(2.5)
            .fixedSize()

            HStack(spacing: 5) {
                AirIconButton(icon: "minus.magnifyingglass", title: L10n.t("缩小 (⌘-)", "Zoom Out (⌘-)"), size: CGSize(width: 26, height: 26)) {
                    model.stepZoom(zoomingIn: false)
                }
                .keyboardShortcut("-", modifiers: .command)

                if !compact {
                    Slider(
                        value: Binding(
                            get: { model.zoom },
                            set: { model.setCustomZoom($0) }
                        ),
                        in: PreviewZoomCalculator.minZoom...PreviewZoomCalculator.maxZoom
                    )
                    .controlSize(.small)
                    .frame(width: 100)
                }

                AirIconButton(icon: "plus.magnifyingglass", title: L10n.t("放大 (⌘+)", "Zoom In (⌘+)"), size: CGSize(width: 26, height: 26)) {
                    model.stepZoom(zoomingIn: true)
                }
                .keyboardShortcut("=", modifiers: .command)

                Menu {
                    Button(L10n.t("适应窗口 (⌘0)", "Fit to Window (⌘0)")) { model.setZoomMode(.fitWindow) }
                    Button(L10n.t("适应宽度 (⌘9)", "Fit to Width (⌘9)")) { model.setZoomMode(.fitWidth) }
                    Button(L10n.t("实际大小 100% (⌘1)", "Actual Size 100% (⌘1)")) { model.setCustomZoom(1.0) }
                    Divider()
                    ForEach([0.25, 0.50, 0.75, 1.50, 2.00, 3.00, 4.00], id: \.self) { level in
                        Button("\(Int(level * 100))%") { model.setCustomZoom(level) }
                    }
                } label: {
                    Text("\(Int((model.zoom * 100).rounded()))%")
                        .font(AirType.captionMedium.monospacedDigit())
                        .frame(width: 50, height: 24)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L10n.t("缩放比例预设（支持触控板双指捏合、⌘+滚轮缩放与空格拖动画布）", "Zoom Presets (Pinch, ⌘+Scroll to zoom, Space+Drag to pan)"))
            }
        }
    }

    private func zoomModePill(id: String, title: String, active: Bool, helpText: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(AirTheme.quickSpring) { action() }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(scheme == .dark ? AirTheme.glacialBlue.opacity(0.24) : Color.white)
                            .shadow(color: Color.black.opacity(scheme == .dark ? 0.22 : 0.08), radius: 2, y: 1)
                            .matchedGeometryEffect(id: "editor-zoom-pill", in: zoomPillNS)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}
