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
        case .region: L10n.t("截图", "Area")
        case .scrolling: L10n.t("长图", "Scroll")
        case .recordMP4: L10n.t("录屏", "Video")
        case .recordGIF: "GIF"
        case .ocr: L10n.t("OCR", "OCR")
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

enum CaptureSelectionAspect: CaseIterable, Hashable {
    case free, square, wide

    var title: String {
        switch self {
        case .free: L10n.t("自由选区", "Freeform")
        case .square: "1:1"
        case .wide: "16:9"
        }
    }

    var ratio: CGFloat? {
        switch self {
        case .free: nil
        case .square: 1
        case .wide: 16.0 / 9.0
        }
    }
}

enum QuickCaptureSwitchAction {
    case tab(QuickCaptureTab)
    case selectionAspect(CaptureSelectionAspect)
    case selectionSnapping(Bool)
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
    var selectionAspect: CaptureSelectionAspect = .free
    var selectionSnapping = true

    func activatePrimaryTab(_ tab: QuickCaptureTab) {
        if visibleTabs.contains(tab) {
            activeTab = tab
            secondaryLabel = nil
        } else {
            activeTab = nil
            secondaryLabel = tab.title
        }
    }

    func showMode(for mode: CaptureMode) {
        switch mode {
        case .region:
            activatePrimaryTab(.region)
        case .scrolling:
            activatePrimaryTab(.scrolling)
        case .silentOCR:
            activatePrimaryTab(.ocr)
        case .recordRegion, .recordFullScreen:
            activatePrimaryTab(.recordMP4)
        case .recordGIF:
            activatePrimaryTab(.recordGIF)
        case .recordWindow:
            activeTab = nil; secondaryLabel = L10n.t("窗口录屏", "Rec Window")
        case .recordWindowGIF:
            activeTab = nil; secondaryLabel = L10n.t("窗口 GIF", "Window GIF")
        case .window:
            activeTab = nil; secondaryLabel = L10n.t("窗口截图", "Window")
        case .fullScreen:
            activeTab = nil; secondaryLabel = L10n.t("全屏截图", "Full Screen")
        case .colorPicker:
            activeTab = nil; secondaryLabel = L10n.t("屏幕取色", "Color Picker")
        case .measure:
            activeTab = nil; secondaryLabel = L10n.t("像素测量", "Ruler")
        case .mirrorRegion:
            activeTab = nil; secondaryLabel = L10n.t("区域镜像", "Area Mirror")
        case .mirrorWindow:
            activeTab = nil; secondaryLabel = L10n.t("窗口镜像", "Window Mirror")
        }
    }
}

struct CaptureModeDock: View {
    let state: CaptureModeDockState
    let onAction: (QuickCaptureSwitchAction) -> Void
    let onDragDelta: (CGSize) -> Void
    let onSizeChanged: (CGSize) -> Void

    @Namespace private var activePillNS
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredTab: QuickCaptureTab?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        HStack(spacing: 5) {
            // Tactile 6-dot drag grip so the user can reposition the dock anywhere on screen.
            DragGripHandle(onDragDelta: onDragDelta)
                .help(L10n.t("拖动移动模式切换条", "Drag to reposition mode bar"))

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
                .help(L10n.t("当前正在自动归集到该项目物料集", "Auto-collecting captures into this Project Kit"))
            }

            Rectangle()
                .fill(AirTheme.floatingInk(scheme).opacity(0.18))
                .frame(width: 1, height: 22)
                .padding(.horizontal, 4)

            Menu {
                let hiddenPrimary = QuickCaptureTab.allCases.filter { !state.visibleTabs.contains($0) }
                if !hiddenPrimary.isEmpty {
                    Section(L10n.t("已折叠的常用模式", "Hidden Modes")) {
                        ForEach(hiddenPrimary) { tab in
                            Button { onAction(.tab(tab)) } label: {
                                Label("\(tab.title) (\(tab.shortcutDigit))", systemImage: tab.icon)
                            }
                        }
                    }
                    Divider()
                }
                Section(L10n.t("更多捕捉模式", "More Capture Modes")) {
                    Button { onAction(.window) } label: {
                        Label(L10n.t("窗口截图", "Capture Window"), systemImage: "macwindow")
                    }
                    Button { onAction(.fullScreen) } label: {
                        Label(L10n.t("全屏截图", "Capture Full Screen"), systemImage: "rectangle.dashed")
                    }
                    Button { onAction(.recordFullScreen) } label: {
                        Label(L10n.t("全屏录屏", "Record Full Screen"), systemImage: "record.circle.fill")
                    }
                    Button { onAction(.recordWindow) } label: {
                        Label(L10n.t("录制指定窗口 (MP4)", "Record Window (MP4)"), systemImage: "macwindow.badge.plus")
                    }
                    Button { onAction(.recordWindowGIF) } label: {
                        Label(L10n.t("录制指定窗口 (GIF)", "Record Window (GIF)"), systemImage: "photo.on.rectangle.angled")
                    }
                    Button { onAction(.delayRegion3s) } label: {
                        Label(L10n.t("延时 3 秒 · 区域截图", "3s Delayed Area Capture"), systemImage: "timer")
                    }
                }
                Divider()
                Section(L10n.t("选区辅助", "Area Selection")) {
                    Picker(L10n.t("选区比例", "Aspect Ratio"), selection: Binding(
                        get: { state.selectionAspect }, set: { onAction(.selectionAspect($0)) }
                    )) {
                        ForEach(CaptureSelectionAspect.allCases, id: \.self) { aspect in
                            Text(aspect.title).tag(aspect)
                        }
                    }
                    Toggle(L10n.t("吸附窗口边缘", "Snap to Window Edges"), isOn: Binding(
                        get: { state.selectionSnapping }, set: { onAction(.selectionSnapping($0)) }
                    ))
                }
                Divider()
                Section(L10n.t("测量与工具", "Inspect & Measure")) {
                    Button { onAction(.colorPicker) } label: {
                        Label(L10n.t("屏幕取色", "Color Picker"), systemImage: "eyedropper")
                    }
                    Button { onAction(.measure) } label: {
                        Label(L10n.t("像素测量", "Pixel Ruler & Spacing"), systemImage: "ruler")
                    }
                }
                Divider()
                Section(L10n.t("演示与实时镜像", "Present & Mirror")) {
                    Button { onAction(.whiteboard) } label: {
                        Label(L10n.t("开启演示画板", "Screen Whiteboard"), systemImage: "scribble.variable")
                    }
                    Button { onAction(.mirrorRegion) } label: {
                        Label(L10n.t("区域实时镜像", "Live Area Mirror"), systemImage: "rectangle.on.rectangle")
                    }
                    Button { onAction(.mirrorWindow) } label: {
                        Label(L10n.t("窗口实时镜像", "Live Window Mirror"), systemImage: "macwindow.on.rectangle")
                    }
                }
                Divider()
                Section(L10n.t("窗口与设置", "Workspace & Settings")) {
                    Button { onAction(.openLibrary) } label: {
                        Label(L10n.t("资料库与历史 (⌘L)", "Library & History (⌘L)"), systemImage: "tray.full")
                    }
                    Button { onAction(.openSettings) } label: {
                        Label(L10n.t("切换条与偏好设置…", "Preferences…"), systemImage: "gearshape")
                    }
                }
            } label: {
                Group {
                    if let label = state.secondaryLabel {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 13, weight: .semibold))
                            Text(label)
                                .font(.system(size: 13.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 36)
                        .foregroundStyle(AirTheme.activePillInk(scheme))
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AirTheme.activePillFill(scheme))
                                .overlay {
                                    if AirGlassRuntime.shared.isLiquidGlassActive {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(AirTheme.glassSelectedBorder(scheme), lineWidth: 0.85)
                                    }
                                }
                                .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.14), radius: 2, y: 1)
                        )
                    } else {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                            .frame(width: 36, height: 36)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.t("更多模式：窗口截图、取色、像素测量、演示画板与设置", "More modes: Window, Color Picker, Ruler, Whiteboard & Settings"))

            AirIconButton(icon: "xmark", title: L10n.t("取消 (Esc)", "Cancel (Esc)"), size: CGSize(width: 34, height: 34), iconSize: 14) {
                onAction(.cancel)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            if !AirGlassRuntime.shared.isLiquidGlassActive {
                shape.fill(AirTheme.floatingSurfaceFill(scheme))
            }
        }
        .overlay(
            shape.strokeBorder(
                AirGlassRuntime.shared.isLiquidGlassActive
                    ? AnyShapeStyle(LinearGradient(
                        colors: [
                            Color.white.opacity(scheme == .dark ? 0.36 : 0.72),
                            Color.white.opacity(scheme == .dark ? 0.10 : 0.18)
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
                    : AnyShapeStyle(AirTheme.floatingBorder(scheme)),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        )
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: onSizeChanged)
        .opacity(state.isDimmed ? 0.22 : 1.0)
        .animation(AirTheme.gentleEase, value: state.isDimmed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.t("捕捉模式切换", "Capture Mode Switcher"))
    }

    private func tabButton(_ tab: QuickCaptureTab) -> some View {
        let isActive = state.activeTab == tab
        let isHovered = hoveredTab == tab
        let useGlass = AirGlassRuntime.shared.isLiquidGlassActive
        let pillShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            withAnimation(AirTheme.quickSpring) {
                onAction(.tab(tab))
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: tab.icon)
                    .font(.system(size: 14.5, weight: isActive ? .semibold : .medium))
                    .frame(width: 18, height: 18)
                ZStack {
                    // Reserve semibold width so CJK labels like "长图" never shift or wrap when activated.
                    Text(tab.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .hidden()
                    Text(tab.title)
                        .font(.system(size: 14.5, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(isActive ? AirTheme.activePillInk(scheme) : AirTheme.floatingAdaptiveInk(scheme, emphasized: isHovered))
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background {
                if isActive {
                    pillShape
                        .fill(AirTheme.activePillFill(scheme))
                        .overlay {
                            if useGlass {
                                pillShape.strokeBorder(AirTheme.glassSelectedBorder(scheme), lineWidth: 0.85)
                            }
                        }
                        .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.15), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "ActiveModePill", in: activePillNS)
                } else if isHovered {
                    pillShape
                        .fill(useGlass
                            ? Color.white.opacity(scheme == .dark ? 0.16 : 0.36)
                            : Color.primary.opacity(scheme == .dark ? 0.12 : 0.08))
                }
            }
            .contentShape(pillShape)
        }
        .buttonStyle(AirPressButtonStyle())
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) {
                hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
            }
        }
        .help(L10n.t("\(tab.title)（快捷键 \(tab.shortcutDigit)）", "\(tab.title) (Shortcut \(tab.shortcutDigit))"))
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
