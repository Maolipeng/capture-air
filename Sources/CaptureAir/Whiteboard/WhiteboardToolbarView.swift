import AppKit
import CaptureAirCore
import SwiftUI

struct WhiteboardToolbarView: View {
    @Bindable var state: WhiteboardState
    let toggleClickThrough: () -> Void
    let toggleCollapse: () -> Void
    let undo: () -> Void
    let redo: () -> Void
    let clear: () -> Void
    let snapshot: () -> Void
    let quickSave: () -> Void
    let close: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if state.isCollapsed {
            collapsedBody
        } else {
            expandedBody
        }
    }

    @ViewBuilder
    private var collapsedBody: some View {
        let modeAccent = state.isClickThrough ? AirTheme.adaptiveAmber : AirTheme.glacialBlue
        AirFloatingChrome(cornerRadius: 23, padding: 7) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 6) {
                    AirPanelDragGrip(height: 30, onDoubleClick: toggleCollapse)
                    AirLiveDot(color: modeAccent, pulsing: !state.isClickThrough)
                        .allowsHitTesting(false)
                    Button(action: toggleClickThrough) {
                        Text(state.isClickThrough ? L10n.t("恢复绘制", "Resume") : L10n.t("操作桌面", "Interact"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(
                                state.isClickThrough ? AirTheme.adaptiveAmber : .clear,
                                in: Capsule()
                            )
                            .airSelectionLens(active: !state.isClickThrough, in: Capsule(), scheme: scheme)
                            .foregroundStyle(state.isClickThrough ? Color.black : AirTheme.activePillInk(scheme))
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .help(L10n.t("切换绘制与桌面操作（Tab）", "Toggle Draw / Desktop Interaction (Tab)"))

                    AirIconButton(
                        icon: "chevron.down.circle",
                        title: L10n.t("展开画板工具条", "Expand Whiteboard Toolbar"),
                        size: CGSize(width: 28, height: 28),
                        iconSize: 14,
                        action: toggleCollapse
                    )
                    AirIconButton(
                        icon: "xmark",
                        title: L10n.t("退出演示画板 (Esc)", "Exit Whiteboard (Esc)"),
                        size: CGSize(width: 26, height: 26),
                        iconSize: 12.5,
                        action: close
                    )
                }
            }
            .frame(width: 218, height: 32)
        }
        .fixedSize()
    }

    @ViewBuilder
    private var expandedBody: some View {
        let modeAccent = state.isClickThrough ? AirTheme.adaptiveAmber : AirTheme.glacialBlue
        AirFloatingChrome(cornerRadius: 24, padding: 9) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 4) {
                    AirPanelDragGrip(height: 32, onDoubleClick: toggleCollapse)
                    AirLiveDot(color: modeAccent, pulsing: !state.isClickThrough)
                        .allowsHitTesting(false)
                    Divider().frame(height: 18)

                    ForEach([WhiteboardTool.pen, .arrow, .highlighter, .laser, .eraser]) { tool in
                        AirIconButton(
                            icon: tool.symbol,
                            title: tool.title,
                            isSelected: state.tool == tool && !state.isClickThrough,
                            size: CGSize(width: 30, height: 32)
                        ) {
                            state.selectTool(tool)
                            if state.isClickThrough { toggleClickThrough() }
                        }
                    }

                    Menu {
                        ForEach([WhiteboardTool.rectangle, .ellipse, .number, .label]) { tool in
                            Button {
                                state.selectTool(tool)
                                if state.isClickThrough { toggleClickThrough() }
                            } label: {
                                Label(tool.title, systemImage: tool.symbol)
                            }
                        }
                    } label: {
                        Image(systemName: [.rectangle, .ellipse, .number, .label].contains(state.tool) ? state.tool.symbol : "square.on.circle")
                            .frame(width: 24, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .accessibilityLabel(L10n.t("形状、步骤编号和标签", "Shapes, Step Numbers and Callouts"))
                    .fixedSize()
                    .help(L10n.t("形状、步骤编号和标签", "Shapes, Step Numbers and Callouts"))

                    // 1-click inline quick color dots for whiteboard arrows, pens, highlighter & laser.
                    AirColorSwatchGrid(
                        selected: state.color,
                        colors: [.red, .orange, .yellow, .green, .blue, .white],
                        dotSize: 14,
                        spacing: 4
                    ) { chosen in
                        state.selectColor(chosen)
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 32)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    Divider().frame(height: 18)

                    Button(action: toggleClickThrough) {
                        Label(
                            state.isClickThrough ? L10n.t("恢复绘制", "Resume") : L10n.t("操作桌面", "Interact"),
                            systemImage: state.isClickThrough ? "hand.draw" : "cursorarrow.click"
                        )
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 100, height: 30)
                            .background(
                                state.isClickThrough ? AirTheme.adaptiveAmber : .clear,
                                in: Capsule()
                            )
                            .airSelectionLens(active: !state.isClickThrough, in: Capsule(), scheme: scheme)
                            .foregroundStyle(
                                state.isClickThrough
                                    ? Color.black
                                    : AirTheme.activePillInk(scheme)
                            )
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .help(L10n.t("切换绘制与桌面操作（Tab）", "Toggle Draw / Desktop Interaction (Tab)"))

                    AirIconButton(icon: "arrow.uturn.backward", title: L10n.t("撤销 (⌘Z)", "Undo (⌘Z)"), isDisabled: !state.canUndo, size: CGSize(width: 30, height: 30), action: undo)
                    AirIconButton(icon: "arrow.uturn.forward", title: L10n.t("重做 (⇧⌘Z)", "Redo (⇧⌘Z)"), isDisabled: !state.canRedo, size: CGSize(width: 30, height: 30), action: redo)
                    AirIconButton(icon: "trash", title: L10n.t("清屏", "Clear All"), isDisabled: !state.canClear, size: CGSize(width: 30, height: 30), action: clear)
                    AirIconButton(icon: "camera", title: L10n.t("把画板合成为截图", "Snapshot Whiteboard"), isDisabled: state.isSaving, size: CGSize(width: 30, height: 30), action: snapshot)
                    AirIconButton(icon: "square.and.arrow.down", title: L10n.t("快速保存到预设目录", "Quick Save to Default Folder"), isDisabled: state.isSaving, size: CGSize(width: 30, height: 30), action: quickSave)
                    AirIconButton(icon: "minus", title: L10n.t("收起为迷你胶囊（可拖动）", "Collapse to Mini Pill (Draggable)"), size: CGSize(width: 28, height: 30), iconSize: 13, action: toggleCollapse)

                    Button(action: close) {
                        Text(L10n.t("退出", "Exit"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                            .padding(.horizontal, 11)
                            .frame(height: 30)
                            .background(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(AirTheme.floatingBorder(scheme), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .help(L10n.t("退出演示画板 (Esc)", "Exit Whiteboard (Esc)"))
                    .padding(.leading, 2)
                }
            }
            .frame(width: 768, height: 40)
        }
        .fixedSize()
    }
}
