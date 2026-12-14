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
    @ObservationIgnored var editingToolbarInWindow: (() -> CGRect?)?
    var isCompact = false
    var buttonHeight: CGFloat { isCompact ? 36 : 42 }
    var menuOpenRequest = 0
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
    static let glassCornerRadius: CGFloat = 21

    let state: CaptureModeDockState
    let usesGlass: Bool
    let onAction: (QuickCaptureSwitchAction) -> Void
    let onDragDelta: (CGSize) -> Void
    let onSizeChanged: (CGSize) -> Void
    var onDragEnded: () -> Void = {}

    @Namespace private var activePillNS
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredTab: QuickCaptureTab?
    @State private var tabFrames: [QuickCaptureTab: CGRect] = [:]
    @GestureState private var drag: LensDrag?

    private struct LensDrag {
        let location: CGPoint
        let direction: CGFloat
    }

    private let tabCoordinateSpace = "CaptureModeTabs"

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: usesGlass ? Self.glassCornerRadius : 15, style: .continuous)
        HStack(spacing: 5) {
            // Tactile 6-dot drag grip so the user can reposition the dock anywhere on screen.
            CaptureBarGrip(onDragDelta: onDragDelta, onDragEnded: onDragEnded, dockHeight: state.buttonHeight)
                .background(usesGlass ? AirTheme.dockBacking(scheme, increased: contrast == .increased, control: true) : .clear, in: Capsule())
                .help(L10n.t("拖动移动模式切换条", "Drag to reposition mode bar"))

            tabs

            if !state.isCompact, let badge = state.activeProjectKitBadge {
                HStack(spacing: 5) {
                    AirLiveDot(color: .green, size: 6.5, pulsing: true)
                    Text(badge)
                        .truncationMode(.middle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AirTheme.floatingInk(scheme))
                        .lineLimit(1)
                        .frame(maxWidth: 140)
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

            CaptureModeMenu(state: state, usesGlass: usesGlass, onAction: onAction)

            AirIconButton(icon: "xmark", title: L10n.t("取消 (Esc)", "Cancel (Esc)"),
                          size: CGSize(width: state.buttonHeight, height: state.buttonHeight), iconSize: state.isCompact ? 14 : 16,
                          foregroundInk: usesGlass ? AirTheme.floatingInk(scheme) : nil) {
                onAction(.cancel)
            }
            .background(usesGlass ? AirTheme.dockBacking(scheme, increased: contrast == .increased, control: true) : .clear, in: Circle())
        }
        .padding(.horizontal, usesGlass ? 8 : 10)
        .padding(.vertical, state.isCompact ? 7 : 8)
        .background {
            if usesGlass {
                if contrast == .increased {
                    shape.fill(AirTheme.neutralGlassBacking(scheme).opacity(0.30))
                }
            } else {
                shape
                    .fill(AirTheme.floatingSurfaceFill(scheme))
                    .strokeBorder(AirTheme.floatingBorder(scheme), lineWidth: 1)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: onSizeChanged)
        .opacity(state.isDimmed ? 0.22 : 1.0)
        .animation(AirTheme.gentleEase, value: state.isDimmed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.t("捕捉模式切换", "Capture Mode Switcher"))
    }

    @ViewBuilder
    private var tabs: some View {
        let track = CaptureModeTrack(tabs: state.visibleTabs, frames: tabFrames)
        let candidate = drag.flatMap { track.tab(at: $0.location) }
        HStack(spacing: usesGlass ? 4 : 5) {
            ForEach(state.visibleTabs) { tab in
                tabButton(tab, previewing: candidate)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(tabCoordinateSpace)) }) {
                        tabFrames[tab] = $0
                    }
            }
        }
        .background(alignment: .topLeading) {
            if usesGlass, #available(macOS 26.0, *) {
                glassSelectionLens(in: track, candidate: candidate)
            }
        }
        .background(usesGlass ? AirTheme.dockBacking(scheme, increased: contrast == .increased) : .clear, in: Capsule())
        .animation(usesGlass || reduceMotion ? nil : AirTheme.quickSpring, value: candidate ?? state.activeTab)
        .contentShape(Rectangle())
        .coordinateSpace(name: tabCoordinateSpace)
        .highPriorityGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named(tabCoordinateSpace))
                .updating($drag) { value, drag, transaction in
                    transaction.animation = nil
                    // Once horizontal scrubbing begins, tolerate diagonal movement.
                    guard drag != nil || abs(value.translation.width) >= abs(value.translation.height) else { return }
                    let prediction = value.predictedEndLocation.x - value.location.x
                    drag = LensDrag(location: value.location, direction: tanh(prediction / 80))
                }
                .onEnded { value in
                    guard drag != nil || abs(value.translation.width) >= abs(value.translation.height),
                          let tab = track.tab(at: value.location), tab != state.activeTab else { return }
                    withAnimation(reduceMotion ? nil : AirTheme.smoothSpring) {
                        onAction(.tab(tab))
                    }
                }
        )
    }

    @available(macOS 26.0, *)
    private func glassSelectionLens(in track: CaptureModeTrack, candidate: QuickCaptureTab?) -> some View {
        let liveLens = candidate == nil ? nil : drag.flatMap { track.lens(at: $0.location.x) }
        let frame = liveLens ?? state.activeTab.flatMap { tabFrames[$0] } ?? .zero
        let lifted = liveLens != nil && !reduceMotion
        let direction = lifted ? drag?.direction ?? 0 : 0
        let shape = Capsule()
        let rim = LinearGradient(
            stops: [
                .init(color: .white.opacity(lifted ? 0.44 : 0.52), location: 0),
                .init(color: .clear, location: 0.30),
                .init(color: .clear, location: 0.70),
                .init(color: .white.opacity(lifted ? 0.34 : 0.38), location: 1)
            ],
            startPoint: UnitPoint(x: 0.10, y: 0.20),
            endPoint: UnitPoint(x: 0.90, y: 0.80)
        )
        let bevel = LinearGradient(
            stops: [
                .init(color: .white.opacity(lifted ? 0.36 : 0.25), location: 0),
                .init(color: .clear, location: 0.36),
                .init(color: .clear, location: 0.60),
                .init(color: .black.opacity(lifted ? 0.40 : 0.30), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )

        return Color.clear
            .frame(width: lifted ? frame.width + 4 + abs(direction) * 6 : frame.width, height: state.buttonHeight + (lifted ? 2 : -2))
            .glassEffect(.clear, in: shape)
            .overlay {
                shape.fill(LinearGradient(colors: [AirTheme.iceHighlight.opacity(lifted ? 0.23 : 0.14),
                    .clear, AirTheme.iceHighlight.opacity(0.065)], startPoint: .topLeading, endPoint: .bottomTrailing))
                shape.strokeBorder(rim, lineWidth: contrast == .increased ? 1.5 : 1)
                CaptureModeLensReflection(direction: direction, lift: lifted ? 1 : 0)
                    .animation(reduceMotion || lifted ? nil : .easeOut(duration: 0.24), value: lifted)
                shape.inset(by: 1).strokeBorder(bevel, lineWidth: 1.5)
            }
            .offset(y: lifted ? -1 : 0)
            .background {
                shape
                    .strokeBorder(.black.opacity(lifted ? 0.42 : 0.28), lineWidth: 1.5)
                    .blur(radius: lifted ? 1.8 : 1.1)
                    .offset(y: lifted ? 2.5 : 1)
            }
            .position(x: frame.midX + (lifted ? tanh(((drag?.location.x ?? frame.midX) - frame.midX) / 30) * 4 : 0),
                      y: frame.midY)
            .opacity(frame.isEmpty ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(reduceMotion || liveLens != nil ? nil : AirTheme.smoothSpring, value: state.activeTab)
            .animation(reduceMotion || liveLens != nil ? nil : AirTheme.smoothSpring, value: liveLens != nil)
    }

    private func tabButton(_ tab: QuickCaptureTab, previewing candidate: QuickCaptureTab? = nil) -> some View {
        let isActive = (candidate ?? state.activeTab) == tab
        let isHovered = hoveredTab == tab
        let pillShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            onAction(.tab(tab))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: tab.icon)
                    .font(.system(size: state.isCompact ? 14.5 : 16, weight: isActive ? .semibold : .medium))
                    .frame(width: 18, height: 18)
                if !state.isCompact {
                    // Reserve semibold width so CJK labels like "长图" never shift or wrap when activated.
                    ZStack {
                        Text(tab.title)
                            .font(.system(size: state.isCompact ? 14.5 : 16, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .hidden()
                        Text(tab.title)
                            .font(.system(size: state.isCompact ? 14.5 : 16, weight: isActive ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .foregroundStyle(usesGlass
                ? AirTheme.dockInk(scheme, selected: isActive)
                : (isActive ? AirTheme.selectedPillInk(scheme) : AirTheme.floatingInk(scheme)))
            .padding(.horizontal, state.isCompact ? 8 : 18)
            .frame(height: state.buttonHeight)
            .background {
                if isActive, !usesGlass {
                    pillShape
                        .fill(AirTheme.selectedPillFill(scheme))
                        .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.15), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "ActiveModePill", in: activePillNS)
                } else if isHovered, !isActive, drag == nil {
                    pillShape
                        .fill(usesGlass
                            ? AirTheme.floatingInk(scheme).opacity(0.07)
                            : Color.primary.opacity(scheme == .dark ? 0.12 : 0.08))
                }
            }
            .contentShape(pillShape)
        }
        .buttonStyle(AirPressButtonStyle())
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(state.activeTab == tab ? .isSelected : [])
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) {
                hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
            }
        }
        .help(L10n.t("\(tab.title)（快捷键 \(tab.shortcutDigit)）", "\(tab.title) (Shortcut \(tab.shortcutDigit))"))
    }
}

struct CaptureModeTrack {
    private let tabs: [(tab: QuickCaptureTab, frame: CGRect)]

    init(tabs: [QuickCaptureTab], frames: [QuickCaptureTab: CGRect]) {
        self.tabs = tabs.compactMap { tab in
            guard let frame = frames[tab], !frame.isEmpty else { return nil }
            return (tab, frame)
        }
        .sorted { $0.frame.midX < $1.frame.midX }
    }

    func tab(at point: CGPoint) -> QuickCaptureTab? {
        guard let first = tabs.first?.frame, let last = tabs.last?.frame,
              first.union(last).insetBy(dx: -14, dy: -14).contains(point) else { return nil }
        if let hit = tabs.first(where: { ($0.frame.minX...$0.frame.maxX).contains(point.x) }) { return hit.tab }
        return tabs.min { abs($0.frame.midX - point.x) < abs($1.frame.midX - point.x) }?.tab
    }

    func lens(at pointerX: CGFloat) -> CGRect? {
        guard let first = tabs.first?.frame, let last = tabs.last?.frame else { return nil }
        let x = min(max(pointerX, first.midX), last.midX)
        guard let index = tabs.firstIndex(where: { $0.frame.midX >= x }), index > 0 else {
            return first
        }
        let left = tabs[index - 1].frame
        let right = tabs[index].frame
        let progress = (x - left.midX) / (right.midX - left.midX)
        let eased = progress * progress * (3 - 2 * progress)
        let width = left.width + (right.width - left.width) * eased
        return CGRect(x: x - width / 2, y: left.minY, width: width, height: left.height)
    }
}

private struct CaptureModeLensReflection: View, Animatable {
    nonisolated var direction: CGFloat
    nonisolated var lift: CGFloat

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(direction, lift) }
        set { (direction, lift) = (newValue.first, newValue.second) }
    }

    var body: some View {
        let leadingEdge = 0.50 + direction * 0.32
        let centerX = 0.25 + (leadingEdge - 0.25) * lift
        let strength = 0.28 + (0.18 + abs(direction) * 0.20) * lift
        return Capsule().strokeBorder(
            RadialGradient(colors: [.white.opacity(strength), .clear],
                           center: UnitPoint(x: centerX, y: 0.06), startRadius: 1, endRadius: 26 - 6 * lift),
            lineWidth: 1.35
        )
    }
}

struct CaptureBarGrip: View {
    let onDragDelta: (CGSize) -> Void
    let onDragEnded: () -> Void
    var dockHeight: CGFloat?
    private var isDock: Bool { dockHeight != nil }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .rotationEffect(.degrees(90))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(AirTheme.floatingInk(scheme).opacity(isDock ? 0.86 : 0.46))
            .frame(width: isDock ? 24 : 20, height: dockHeight ?? 34)
            .contentShape(Rectangle())
            .overlay { CaptureGripTracking(onDragDelta: onDragDelta, onDragEnded: onDragEnded) }
    }
}

// The hosting view moves with the grip. Track in window coordinates so moving
// the bar cannot feed back into the next pointer delta.
private struct CaptureGripTracking: NSViewRepresentable {
    let onDragDelta: (CGSize) -> Void
    let onDragEnded: () -> Void

    func makeNSView(context: Context) -> GripView { GripView() }

    func updateNSView(_ view: GripView, context: Context) {
        view.onDragDelta = onDragDelta
        view.onDragEnded = onDragEnded
    }

    final class GripView: NSView {
        var onDragDelta: ((CGSize) -> Void)?
        var onDragEnded: (() -> Void)?
        private var lastPoint: CGPoint?
        private var moved = false

        override func mouseDown(with event: NSEvent) {
            lastPoint = event.locationInWindow
            moved = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let previous = lastPoint else { return }
            let point = event.locationInWindow
            guard point != previous else { return }
            lastPoint = point
            moved = true
            // The capture canvas is flipped relative to the window.
            onDragDelta?(CGSize(width: point.x - previous.x, height: previous.y - point.y))
        }

        override func mouseUp(with event: NSEvent) {
            lastPoint = nil
            if moved { onDragEnded?() }
        }
    }
}
