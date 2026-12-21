import CaptureAirCore
import SwiftUI

@MainActor
@Observable
final class ScrollControlsState {
    var progress = ScrollProgress()
    var isFinishing = false
    var stitchingProgress: Double?
    var isCancellingStitch = false
    var canRetryStitch = false
    var finishAcceptedOnly = false
    var isAutoScrolling = false
    var needsAccessibilityPrompt = false
    var autoScrollNotice: String? = nil
    var showsPreview = false
    var excludeFloatingOverlays = true
    var cleanupOptions = ScrollCleanupOptions()
}

struct ScrollCaptureToolbar: View {
    let state: ScrollControlsState
    let size: CGSize
    let finish: () -> Void
    let cancel: () -> Void
    let cancelStitch: () -> Void
    let undo: () -> Void
    let toggleAutoScroll: () -> Void
    let togglePreview: () -> Void
    let toggleExcludeFloatingOverlays: () -> Void
    let updateCleanupOptions: (ScrollCleanupOptions, String) -> Void
    let requestAccessibility: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var status: String {
        state.isFinishing ? L10n.t("正在合成长图…", "Stitching long image…")
            : state.autoScrollNotice ?? state.progress.status
    }

    private var autoScrollHelp: String {
        if state.isAutoScrolling { return L10n.t("暂停自动滚动", "Pause automatic scrolling") }
        return state.progress.latestEdge == .top
            ? L10n.t("自动向上滚动并拼接", "Automatically scroll up and stitch")
            : L10n.t("自动向下滚动并拼接", "Automatically scroll down and stitch")
    }

    private var finishTitle: String {
        if state.finishAcceptedOnly { return L10n.t("完成已拼接部分", "Finish Captured Portion") }
        return state.canRetryStitch ? L10n.t("重试拼接", "Retry Stitch") : L10n.t("完成长截图", "Finish Scrolling Capture")
    }

    private var excludeFloatingHelp: String {
        state.excludeFloatingOverlays
            ? L10n.t("忽略桌面浮窗（已开启）：排除外部悬浮条与置顶小窗，不影响取证", "Ignore Desktop Overlays (On): excludes external floating widgets without altering target window pixels")
            : L10n.t("忽略桌面浮窗（已关闭）：包含选区上方的外部浮窗", "Ignore Desktop Overlays (Off): captures floating widgets over the region")
    }

    private var cleanupHelp: String {
        let opts = state.cleanupOptions
        guard opts.isAnyEnabled else {
            return L10n.t("长图净化（原图模式）：保留页面原始像素，适合取证", "Scroll Cleanup (Raw Mode): preserves original pixels for evidence")
        }
        var active: [String] = []
        if opts.removeScrollbars { active.append(L10n.t("去除滚动条", "Remove Scrollbars")) }
        if opts.suppressStationaryOverlays { active.append(L10n.t("去除页面浮标", "Remove Floating Badges")) }
        if opts.trimStickyFooter { active.append(L10n.t("裁掉底部固定栏", "Trim Sticky Footer")) }
        switch opts.sidebarHandling {
        case .freeze: active.append(L10n.t("侧边栏不重复", "Freeze Sidebars"))
        case .crop: active.append(L10n.t("裁掉固定侧边栏", "Crop Sidebars"))
        case .keep: break
        }
        let summary = active.joined(separator: L10n.t("、", ", "))
        return L10n.t("长图净化（\(summary)）：点击配置或切换原图模式", "Scroll Cleanup (\(summary)): click to configure or switch to raw mode")
    }

    var body: some View {
        HStack(spacing: 4) {
            AirPanelDragGrip(height: 28)
            AirIconButton(
                icon: state.isAutoScrolling ? "pause.fill" : "play.fill",
                title: autoScrollHelp,
                isSelected: state.isAutoScrolling,
                isDisabled: state.isFinishing, size: CGSize(width: 28, height: 28), action: toggleAutoScroll
            )
            if state.needsAccessibilityPrompt {
                AirIconButton(icon: "lock", title: L10n.t("授权自动滚动", "Authorize Auto-Scroll"),
                              size: CGSize(width: 26, height: 28), action: requestAccessibility)
            }
            previewButton
            AirIconButton(icon: "arrow.uturn.backward", title: L10n.t("撤回上一段", "Undo Last Segment"),
                          isDisabled: !state.progress.canUndo || state.isFinishing,
                          size: CGSize(width: 26, height: 28), action: undo)
            AirIconButton(
                icon: "square.stack.3d.up.slash",
                title: excludeFloatingHelp,
                isSelected: state.excludeFloatingOverlays,
                isDisabled: state.isFinishing,
                size: CGSize(width: 26, height: 28),
                action: toggleExcludeFloatingOverlays
            )
            cleanupMenuButton
            Divider().frame(height: 18)
            if state.isFinishing {
                ExportProgressIndicator(progress: .processing(fraction: state.stitchingProgress),
                                        message: state.isCancellingStitch ? L10n.t("正在取消拼接", "Cancelling stitch") : status)
                    .frame(maxWidth: .infinity)
            } else {
                Text(status)
                    .font(AirType.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(status)
            }
            if state.isFinishing {
                AirIconButton(icon: "xmark", title: L10n.t("取消拼接，保留采集段", "Cancel Stitch, Keep Segments"),
                              isDisabled: state.isCancellingStitch, size: CGSize(width: 26, height: 28),
                              foregroundInk: AirTheme.cancelInk(scheme), hoverTint: AirTheme.cancelRed, action: cancelStitch)
            } else {
                AirIconButton(icon: "xmark", title: L10n.t("取消长截图", "Cancel Scrolling Capture"),
                              size: CGSize(width: 26, height: 28),
                              foregroundInk: AirTheme.cancelInk(scheme), hoverTint: AirTheme.cancelRed, action: cancel)
            }
            if !state.isFinishing {
                AirPrimaryCTA(title: finishTitle, icon: state.canRetryStitch ? "arrow.clockwise" : "checkmark",
                              height: 28, compact: true,
                              iconOnly: !state.finishAcceptedOnly && !state.canRetryStitch,
                              tone: state.canRetryStitch ? .primary : .confirm, action: finish)
                    .disabled(state.progress.frames == 0)
                    .help(finishTitle)
            }
        }
        .padding(.horizontal, 7)
        .frame(width: size.width, height: size.height)
        .airGlassSurface(in: RoundedRectangle(cornerRadius: 11, style: .continuous), variant: .regular, interactive: false, includeBehindWindowBacking: true, shadowRadius: 10, shadowY: 3)
    }

    private var cleanupMenuButton: some View {
        let opts = state.cleanupOptions
        return Menu {
            Button {
                var next = opts
                next.removeScrollbars.toggle()
                updateCleanupOptions(
                    next,
                    next.removeScrollbars
                        ? L10n.t("已开启「去除滚动条」（完成时自动净化）", "Remove scrollbars: On")
                        : L10n.t("已关闭「去除滚动条」", "Remove scrollbars: Off")
                )
            } label: {
                if opts.removeScrollbars {
                    Label(L10n.t("去除滚动条", "Remove Scrollbars"), systemImage: "checkmark")
                } else {
                    Text(L10n.t("去除滚动条", "Remove Scrollbars"))
                }
            }

            Button {
                var next = opts
                next.suppressStationaryOverlays.toggle()
                updateCleanupOptions(
                    next,
                    next.suppressStationaryOverlays
                        ? L10n.t("已开启「去除页面固定浮标」", "Remove page floating badges: On")
                        : L10n.t("已关闭「去除页面固定浮标」", "Remove page floating badges: Off")
                )
            } label: {
                if opts.suppressStationaryOverlays {
                    Label(L10n.t("去除页面固定浮标", "Remove Floating Badges"), systemImage: "checkmark")
                } else {
                    Text(L10n.t("去除页面固定浮标", "Remove Floating Badges"))
                }
            }

            Button {
                var next = opts
                next.trimStickyFooter.toggle()
                updateCleanupOptions(
                    next,
                    next.trimStickyFooter
                        ? L10n.t("已开启「裁掉底部固定栏 / 输入框」", "Trim sticky footer/input bar: On")
                        : L10n.t("已关闭「裁掉底部固定栏」", "Trim sticky footer/input bar: Off")
                )
            } label: {
                if opts.trimStickyFooter {
                    Label(L10n.t("裁掉底部固定栏 / 输入框", "Trim Sticky Footer / Input"), systemImage: "checkmark")
                } else {
                    Text(L10n.t("裁掉底部固定栏 / 输入框", "Trim Sticky Footer / Input"))
                }
            }

            Divider()

            Section(L10n.t("固定侧边栏处理", "Fixed Sidebars")) {
                sidebarModeButton(.freeze, title: L10n.t("不重复平铺（推荐）", "Freeze (No Repeat)"), notice: L10n.t("固定侧边栏：首帧保留，下方自然延伸", "Fixed sidebars: Freeze without repeating"))
                sidebarModeButton(.crop, title: L10n.t("自动裁掉侧边栏", "Auto-Crop Sidebars"), notice: L10n.t("固定侧边栏：完成时自动裁切，仅保留滚动区", "Fixed sidebars: Auto-crop to scrollable pane"))
                sidebarModeButton(.keep, title: L10n.t("保留原样", "Keep Original"), notice: L10n.t("固定侧边栏：保留原始拼接画面", "Fixed sidebars: Keep original"))
            }

            Divider()

            Button {
                updateCleanupOptions(
                    .raw,
                    L10n.t("已切换为「原图模式」（关闭全部净化，适合取证）", "Raw evidence mode: all cleanup disabled")
                )
            } label: {
                if !opts.isAnyEnabled {
                    Label(L10n.t("原图模式（取证）", "Raw Mode (Evidence)"), systemImage: "checkmark")
                } else {
                    Text(L10n.t("原图模式（取证）", "Raw Mode (Evidence)"))
                }
            }
        } label: {
            Image(systemName: "wand.and.rays")
                .font(AirType.control)
                .foregroundStyle(opts.isAnyEnabled ? AirTheme.glacialBlue : Color.primary)
                .frame(width: 26, height: 28)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26, height: 28)
        .disabled(state.isFinishing)
        .accessibilityLabel(cleanupHelp)
        .help(cleanupHelp)
    }

    private func sidebarModeButton(_ mode: ScrollSidebarHandling, title: String, notice: String) -> some View {
        let isSelected = state.cleanupOptions.sidebarHandling == mode
        return Button {
            var next = state.cleanupOptions
            next.sidebarHandling = mode
            updateCleanupOptions(next, notice)
        } label: {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var previewButton: some View {
        let title = state.showsPreview ? L10n.t("隐藏预览", "Hide Preview") : L10n.t("显示预览", "Show Preview")
        return Button(action: togglePreview) {
            if !state.showsPreview, let tile = state.progress.latestEdge == .top
                ? state.progress.previewTiles.first : state.progress.previewTiles.last {
                Image(decorative: tile.image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 20, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .frame(width: 28, height: 28)
            } else {
                Image(systemName: "rectangle.on.rectangle")
                    .font(AirType.control)
                    .foregroundStyle(state.showsPreview ? AirTheme.glacialBlue : Color.primary)
                    .frame(width: 28, height: 28)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }
}

struct ScrollPreviewPanel: View {
    let state: ScrollControlsState
    let size: CGSize
    let close: () -> Void
    let moveSeam: (Int) -> Void
    let setSeam: (Int, ScrollSeamPreview.ID) -> Void
    let undo: () -> Void
    let setSeamPreviewEnabled: (Bool) -> Void
    @State private var showSeam = false

    var body: some View {
        VStack(spacing: 5) {
            ScrollCapturePreview(progress: state.progress, showSeam: $showSeam,
                                 previewHeight: size.height - (showSeam ? 68 : 42),
                                 onClose: close, setSeam: setSeam, isFinishing: state.isFinishing)
            if showSeam {
                HStack(spacing: 4) {
                    Text(L10n.t("拖动接缝线", "Drag the Seam"))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    AirIconButton(icon: "arrow.up", title: L10n.t("接缝上移 4 px", "Move Seam Up 4 px"),
                                  isDisabled: !canMoveSeam(-4), size: CGSize(width: 24, height: 22)) { moveSeam(-4) }
                    AirIconButton(icon: "arrow.down", title: L10n.t("接缝下移 4 px", "Move Seam Down 4 px"),
                                  isDisabled: !canMoveSeam(4), size: CGSize(width: 24, height: 22)) { moveSeam(4) }
                    AirIconButton(icon: "arrow.uturn.backward", title: L10n.t("撤回上一段", "Undo Last Segment"),
                                  isDisabled: !state.progress.canUndo, size: CGSize(width: 24, height: 22), action: undo)
                }
                .frame(height: 21)
                .disabled(state.isFinishing)
            }
        }
        .padding(8)
        .frame(width: size.width, height: size.height)
        .airGlassSurface(in: RoundedRectangle(cornerRadius: 11, style: .continuous), variant: .regular, interactive: false, includeBehindWindowBacking: true, shadowRadius: 10, shadowY: 3)
        .onChange(of: showSeam) { _, active in setSeamPreviewEnabled(active) }
        .onChange(of: state.showsPreview) { _, visible in
            if !visible { showSeam = false }
        }
    }

    private func canMoveSeam(_ delta: Int) -> Bool {
        guard let seam = state.progress.seam, let range = state.progress.seamRange else { return false }
        return delta < 0 ? seam > range.lowerBound : seam < range.upperBound
    }
}
