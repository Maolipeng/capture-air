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
    var isDimmed = false
}

struct CaptureModeDock: View {
    let state: CaptureModeDockState
    let onAction: (QuickCaptureSwitchAction) -> Void
    let onDragDelta: (CGSize) -> Void

    @Namespace private var activePillNS
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            // Tactile 6-dot drag grip so the user can reposition the dock anywhere on screen.
            DragGripHandle(onDragDelta: onDragDelta)
                .help("拖动移动模式切换条")

            ForEach(state.visibleTabs) { tab in
                tabButton(tab)
            }

            Divider()
                .frame(height: 18)
                .padding(.horizontal, 3)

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
                HStack(spacing: 4) {
                    Image(systemName: state.secondaryLabel != nil ? "sparkles" : "ellipsis.circle")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(state.secondaryLabel ?? "更多")
                        .font(.system(size: 12.5, weight: state.secondaryLabel != nil ? .semibold : .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(state.secondaryLabel != nil ? AirTheme.glacialBlue : .primary.opacity(0.86))
                .frame(width: 82, height: 30)
                .background {
                    if state.secondaryLabel != nil {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AirTheme.glacialBlue.opacity(0.18))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(AirTheme.glacialBlue.opacity(0.42), lineWidth: 1)
                            )
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("切换到窗口截图、取色、测量或实时镜像")

            AirIconButton(icon: "xmark", title: "取消 (Esc)", size: CGSize(width: 28, height: 28)) {
                onAction(.cancel)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .fixedSize()
        .opacity(state.isDimmed ? 0.22 : 1.0)
        .animation(AirTheme.gentleEase, value: state.isDimmed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("捕捉模式切换")
    }

    private func tabButton(_ tab: QuickCaptureTab) -> some View {
        let isActive = state.activeTab == tab
        return Button {
            withAnimation(AirTheme.quickSpring) {
                onAction(.tab(tab))
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.icon)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                Text(tab.title)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
            }
            .foregroundStyle(isActive ? activeForeground : .primary.opacity(0.86))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                if isActive {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(activeFill)
                        .shadow(color: AirTheme.glacialBlue.opacity(0.28), radius: 5, y: 1)
                        .matchedGeometryEffect(id: "ActiveModePill", in: activePillNS)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(AirPressButtonStyle())
        .help("\(tab.title)（快捷键 \(tab.shortcutDigit)）")
    }

    private var activeFill: Color {
        scheme == .dark ? AirTheme.iceAction : Color(red: 0.18, green: 0.50, blue: 0.96)
    }

    private var activeForeground: Color {
        scheme == .dark ? AirTheme.iceActionInk : .white
    }
}

private struct DragGripHandle: View {
    let onDragDelta: (CGSize) -> Void
    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .rotationEffect(.degrees(90))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary.opacity(0.75))
            .frame(width: 20, height: 30)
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
