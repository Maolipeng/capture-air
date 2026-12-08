import AppKit
import CaptureAirCore
import SwiftUI

enum QuickCaptureTab: String, CaseIterable, Identifiable {
    case region
    case scrolling
    case recordMP4
    case recordGIF
    case ocr

    var id: String { rawValue }

    var title: String {
        switch self {
        case .region: "截图"
        case .scrolling: "长截图"
        case .recordMP4: "录屏"
        case .recordGIF: "GIF"
        case .ocr: "提取文字"
        }
    }

    var icon: String {
        switch self {
        case .region: "viewfinder"
        case .scrolling: "scroll"
        case .recordMP4: "record.circle"
        case .recordGIF: "photo.stack"
        case .ocr: "text.viewfinder"
        }
    }

    var shortcutDigit: String {
        switch self {
        case .region: "1"
        case .scrolling: "2"
        case .recordMP4: "3"
        case .recordGIF: "4"
        case .ocr: "5"
        }
    }
}

enum QuickCaptureSwitchAction {
    case tab(QuickCaptureTab)
    case window
    case fullScreen
    case recordFullScreen
    case recordWindow
    case recordWindowGIF
    case delayRegion3s
    case colorPicker
    case measure
    case whiteboard
    case mirrorRegion
    case mirrorWindow
    case openLibrary
    case openSettings
    case cancel
}

@MainActor
@Observable
final class CaptureModeDockState {
    var activeTab: QuickCaptureTab? = .region
    var secondaryLabel: String? = nil
    var visibleTabs: [QuickCaptureTab] = QuickCaptureTab.allCases
    var activeProjectKitBadge: String? = nil
    var isDimmed = false
}

struct CaptureModeDock: View {
    let state: CaptureModeDockState
    let onAction: (QuickCaptureSwitchAction) -> Void
    let onDragDelta: (CGSize) -> Void

    @Namespace private var activePillNS
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredTab: QuickCaptureTab?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        HStack(spacing: 5) {
            // Tactile 6-dot drag grip so the user can reposition the dock anywhere on screen.
            DragGripHandle(onDragDelta: onDragDelta)
                .help("拖动移动模式切换条")

            ForEach(state.visibleTabs) { tab in
                tabButton(tab)
            }

            if let badge = state.activeProjectKitBadge {
                HStack(spacing: 5) {
                    AirLiveDot(color: .green, size: 6.5, pulsing: true)
                    Text(badge)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AirTheme.floatingInk(scheme))
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.green.opacity(scheme == .dark ? 0.22 : 0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.green.opacity(0.45), lineWidth: 0.9))
                .help("当前正在自动归集到该项目物料集")
            }

            Rectangle()
                .fill(AirTheme.floatingInk(scheme).opacity(0.18))
                .frame(width: 1, height: 22)
                .padding(.horizontal, 4)

            Menu {
                let hiddenPrimary = QuickCaptureTab.allCases.filter { !state.visibleTabs.contains($0) }
                if !hiddenPrimary.isEmpty {
                    Section("已折叠的常用模式") {
                        ForEach(hiddenPrimary) { tab in
                            Button { onAction(.tab(tab)) } label: {
                                Label("\(tab.title) (\(tab.shortcutDigit))", systemImage: tab.icon)
                            }
                        }
                    }
                    Divider()
                }
                Section("更多捕捉模式") {
                    Button { onAction(.window) } label: {
                        Label("窗口截图", systemImage: "macwindow")
                    }
                    Button { onAction(.fullScreen) } label: {
                        Label("全屏截图", systemImage: "rectangle.dashed")
                    }
                    Button { onAction(.recordFullScreen) } label: {
                        Label("全屏录屏", systemImage: "record.circle.fill")
                    }
                    Button { onAction(.recordWindow) } label: {
                        Label("录制指定窗口 (MP4)", systemImage: "macwindow.badge.plus")
                    }
                    Button { onAction(.recordWindowGIF) } label: {
                        Label("录制指定窗口 (GIF)", systemImage: "photo.on.rectangle.angled")
                    }
                    Button { onAction(.delayRegion3s) } label: {
                        Label("延时 3 秒 · 区域截图", systemImage: "timer")
                    }
                }
                Divider()
                Section("测量与工具") {
                    Button { onAction(.colorPicker) } label: {
                        Label("屏幕取色", systemImage: "eyedropper")
                    }
                    Button { onAction(.measure) } label: {
                        Label("像素测量", systemImage: "ruler")
                    }
                }
                Divider()
                Section("演示与实时镜像") {
                    Button { onAction(.whiteboard) } label: {
                        Label("开启演示画板", systemImage: "scribble.variable")
                    }
                    Button { onAction(.mirrorRegion) } label: {
                        Label("区域实时镜像", systemImage: "rectangle.on.rectangle")
                    }
                    Button { onAction(.mirrorWindow) } label: {
                        Label("窗口实时镜像", systemImage: "macwindow.on.rectangle")
                    }
                }
                Divider()
                Section("窗口与设置") {
                    Button { onAction(.openLibrary) } label: {
                        Label("资料库与历史 (⌘L)", systemImage: "tray.full")
                    }
                    Button { onAction(.openSettings) } label: {
                        Label("切换条与偏好设置…", systemImage: "gearshape")
                    }
                }
            } label: {
                let hasSecondary = state.secondaryLabel != nil
                HStack(spacing: 5) {
                    Image(systemName: hasSecondary ? "sparkles" : "ellipsis.circle")
                        .font(.system(size: 14, weight: hasSecondary ? .semibold : .medium))
                    Text(state.secondaryLabel ?? "更多")
                        .font(.system(size: 14, weight: hasSecondary ? .semibold : .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(hasSecondary ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(0.90))
                .frame(width: 94, height: 36)
                .background {
                    if hasSecondary {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AirTheme.selectedPillFill(scheme))
                            .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.14), radius: 2, y: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("切换到窗口截图、取色、测量或实时镜像")

            AirIconButton(icon: "xmark", title: "取消 (Esc)", size: CGSize(width: 34, height: 34), iconSize: 14) {
                onAction(.cancel)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AirTheme.floatingSurfaceFill(scheme), in: shape)
        .overlay(
            shape.strokeBorder(AirTheme.floatingBorder(scheme), lineWidth: 1)
        )
        .fixedSize()
        .opacity(state.isDimmed ? 0.22 : 1.0)
        .animation(AirTheme.gentleEase, value: state.isDimmed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("捕捉模式切换")
    }

    private func tabButton(_ tab: QuickCaptureTab) -> some View {
        let isActive = state.activeTab == tab
        let isHovered = hoveredTab == tab
        return Button {
            withAnimation(AirTheme.quickSpring) {
                onAction(.tab(tab))
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: tab.icon)
                    .font(.system(size: 14.5, weight: isActive ? .semibold : .medium))
                Text(tab.title)
                    .font(.system(size: 14.5, weight: isActive ? .semibold : .medium))
            }
            .foregroundStyle(isActive ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme).opacity(isHovered ? 1.0 : 0.90))
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background {
                if isActive {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AirTheme.selectedPillFill(scheme))
                        .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.15), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "ActiveModePill", in: activePillNS)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(AirPressButtonStyle())
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) {
                hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
            }
        }
        .help("\(tab.title)（快捷键 \(tab.shortcutDigit)）")
    }
}

private struct DragGripHandle: View {
    let onDragDelta: (CGSize) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .rotationEffect(.degrees(90))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(AirTheme.floatingInk(scheme).opacity(0.48))
            .frame(width: 22, height: 36)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let delta = CGSize(
                            width: value.translation.width - lastTranslation.width,
                            height: value.translation.height - lastTranslation.height
                        )
                        lastTranslation = value.translation
                        onDragDelta(delta)
                    }
                    .onEnded { _ in
                        lastTranslation = .zero
                    }
            )
    }
}
