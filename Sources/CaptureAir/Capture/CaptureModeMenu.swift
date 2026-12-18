import AppKit
import CaptureAirCore
import SwiftUI

struct CaptureModeMenu: View {
    let state: CaptureModeDockState
    let usesGlass: Bool
    let onAction: (QuickCaptureSwitchAction) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var presentation = CaptureModeMenuPresentation()
    @FocusState private var triggerFocused: Bool

    var body: some View {
        Button(action: toggleMenu) {
            if usesGlass, #available(macOS 26.0, *) {
                triggerLabel
                    .foregroundStyle(AirTheme.dockInk(scheme, selected: state.secondaryLabel != nil))
                    .background(AirTheme.dockBacking(scheme, increased: contrast == .increased, control: true), in: Capsule())
                    .contentShape(Capsule())
                    .glassEffect(.clear.interactive(), in: Capsule())
            } else {
                triggerLabel
                    .foregroundStyle(state.secondaryLabel == nil
                        ? AirTheme.floatingInk(scheme) : AirTheme.selectedPillInk(scheme))
                    .background(state.secondaryLabel == nil ? .clear : AirTheme.selectedPillFill(scheme),
                                in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .onHover { if $0 { presentation.prepareHost() } }
        .focusable()
        .focused($triggerFocused)
        .onKeyPress(keys: [.space, .return]) { _ in toggleMenu(); return .handled }
        .onChange(of: state.menuOpenRequest) { _, _ in toggleMenu() }
        .background {
            CaptureModeMenuAnchor(presentation: presentation)
                .accessibilityHidden(true)
        }
        .fixedSize()
        .accessibilityLabel(state.secondaryLabel ?? L10n.t("更多模式", "More Modes"))
        .help(AppEdition.isLite
            ? L10n.t("更多模式：窗口截图、全屏截图、录屏与设置", "More modes: Window, Full Screen, Recording & Settings")
            : L10n.t("更多模式：窗口截图、取色、像素测量、演示画板与设置", "More modes: Window, Color Picker, Ruler, Whiteboard & Settings"))
    }

    private func toggleMenu() {
        let presentation = presentation
        let perform = onAction
        let sections = sections
        let navigation = ModeMenuNavigation(sections: sections) { [weak presentation] action in
            presentation?.dismiss { perform(action) }
        }
        let restoreTrigger = triggerFocused
        presentation.toggle(handleKey: navigation.handleKey, avoiding: state.editingToolbarInWindow?(), returnFocus: {
            if restoreTrigger { DispatchQueue.main.async { triggerFocused = true } }
        }) {
            ModeMenuRows(
                sections: sections, options: selectionOptions, navigation: navigation,
                onDismiss: { [weak presentation] in presentation?.dismiss() }
            )
        }
    }

    private var triggerLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: state.secondaryLabel == nil ? "ellipsis.circle" : "ellipsis")
                .font(.system(size: state.isCompact ? 15 : 17, weight: .medium))
            if !state.isCompact, let title = state.secondaryLabel {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, state.isCompact || state.secondaryLabel == nil ? 0 : 11)
        .frame(minWidth: state.buttonHeight, minHeight: state.buttonHeight)
    }

    private var selectionOptions: ModeSelectionOptions {
        ModeSelectionOptions(state: state, onAction: onAction)
    }

    private var sections: [ModeSection] {
        let hidden = QuickCaptureTab.allCases.filter { !state.visibleTabs.contains($0) }
        var groups: [ModeSection] = []
        if !hidden.isEmpty {
            groups.append(.init(L10n.t("已折叠的常用模式", "Hidden Modes"), .actions(hidden.map { tab in
                .init("\(tab.title) (\(tab.shortcutDigit))", tab.icon, .tab(tab))
            })))
        }
        groups += [
            .init(L10n.t("更多捕捉模式", "More Capture Modes"), .actions([
                .init(L10n.t("窗口截图", "Capture Window"), "macwindow", .window),
                .init(L10n.t("全屏截图", "Capture Full Screen"), "rectangle.dashed", .fullScreen),
                .init(L10n.t("全屏录屏", "Record Full Screen"), "record.circle.fill", .recordFullScreen),
                .init(L10n.t("录制指定窗口 (MP4)", "Record Window (MP4)"), "macwindow.badge.plus", .recordWindow),
                .init(L10n.t("录制指定窗口 (GIF)", "Record Window (GIF)"), "photo.on.rectangle.angled", .recordWindowGIF),
                .init(L10n.t("延时 3 秒 · 区域截图", "3s Delayed Area Capture"), "timer", .delayRegion3s)
            ])),
            .init(L10n.t("选区辅助", "Area Selection"), .selectionOptions),
        ]
        if !AppEdition.isLite {
            groups += [
                .init(L10n.t("测量与工具", "Inspect & Measure"), .actions([
                    .init(L10n.t("屏幕取色", "Color Picker"), "eyedropper", .colorPicker),
                    .init(L10n.t("像素测量", "Pixel Ruler & Spacing"), "ruler", .measure)
                ])),
                .init(L10n.t("演示与实时镜像", "Present & Mirror"), .actions([
                    .init(L10n.t("开启演示画板", "Screen Whiteboard"), "scribble.variable", .whiteboard),
                    .init(L10n.t("区域实时镜像", "Live Area Mirror"), "rectangle.on.rectangle", .mirrorRegion),
                    .init(L10n.t("窗口实时镜像", "Live Window Mirror"), "macwindow.on.rectangle", .mirrorWindow)
                ])),
                .init(L10n.t("窗口与设置", "Workspace & Settings"), .actions([
                    .init(L10n.t("资料库与历史 (⌘L)", "Library & History (⌘L)"), "tray.full", .openLibrary),
                    .init(L10n.t("切换条与偏好设置…", "Preferences…"), "gearshape", .openSettings)
                ]))
            ]
        } else {
            groups.append(
                .init(L10n.t("设置", "Settings"), .actions([
                    .init(L10n.t("切换条与偏好设置…", "Preferences…"), "gearshape", .openSettings)
                ]))
            )
        }
        return groups
    }
}

private struct ModeMenuRows: View {
    let sections: [ModeSection]
    let options: ModeSelectionOptions
    let navigation: ModeMenuNavigation
    let onDismiss: () -> Void

    @Namespace private var selection
    @FocusState private var focusedItem: ModeMenuFocus?

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView { groups }
            .onChange(of: navigation.focus) { _, item in
                focusedItem = item
                if let item { scroll.scrollTo(item) }
            }
            .onChange(of: focusedItem) { _, item in
                // AppKit may restore the previous row after the glass highlight moves.
                // Tab and arrow events already update the navigation model synchronously.
                if item == .aspectRatio || item == .snapping { navigation.focus = item }
            }
            .onAppear { focusedItem = navigation.focus }
        }
        .onExitCommand(perform: onDismiss)
    }

    private var groups: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(sections) { section in
                if section.id != sections.first?.id {
                    Divider().padding(.horizontal, 9)
                }
                Text(section.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.80))
                    .padding(.horizontal, 10)
                    .padding(.top, 3)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 1) {
                    switch section.content {
                    case .actions(let items):
                        ForEach(items) { item in
                            Button { navigation.onCommand(item.action) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: item.symbol).frame(width: 17).accessibilityHidden(true)
                                    Text(item.title).lineLimit(1)
                                }
                            }
                            .buttonStyle(ModeMenuButtonStyle(
                                active: navigation.highlight == .action(item.id),
                                selection: selection
                            ))
                            .onHover { inside in
                                navigation.setHover(.action(item.id), inside: inside)
                            }
                            .focused($focusedItem, equals: .action(item.id))
                            .id(ModeMenuFocus.action(item.id))
                        }
                    case .selectionOptions:
                        VStack(alignment: .leading, spacing: 7) {
                            options.aspectPicker
                                .focused($focusedItem, equals: .aspectRatio)
                                .id(ModeMenuFocus.aspectRatio)
                            options.snappingToggle.toggleStyle(.switch)
                                .focused($focusedItem, equals: .snapping)
                                .id(ModeMenuFocus.snapping)
                        }
                        .font(.system(size: 13))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .padding(9)
        .controlSize(.small)
    }

}

private enum ModeMenuFocus: Hashable {
    case action(String)
    case aspectRatio
    case snapping
}

@MainActor
@Observable
private final class ModeMenuNavigation {
    private let items: [ModeItem]
    private let tabOrder: [ModeMenuFocus]
    let onCommand: (QuickCaptureSwitchAction) -> Void
    var focus: ModeMenuFocus?
    private var trackingPointer = false
    private var hover: ModeMenuFocus?

    // Crossing a gap between rows must not reveal the initial keyboard focus.
    var highlight: ModeMenuFocus? { trackingPointer ? hover : focus }

    func setHover(_ item: ModeMenuFocus, inside: Bool) {
        if inside {
            trackingPointer = true
            hover = item
        } else if hover == item {
            hover = nil
        }
    }

    init(sections: [ModeSection], onCommand: @escaping (QuickCaptureSwitchAction) -> Void) {
        items = sections.flatMap { section -> [ModeItem] in
            guard case .actions(let actions) = section.content else { return [] }
            return actions
        }
        tabOrder = sections.flatMap { section -> [ModeMenuFocus] in
            switch section.content {
            case .actions(let items): items.map { .action($0.id) }
            case .selectionOptions: [.aspectRatio, .snapping]
            }
        }
        focus = items.first.map { .action($0.id) }
        self.onCommand = onCommand
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        guard [48, 125, 126, 36, 76, 49].contains(event.keyCode) else { return false }
        if let hover { focus = hover }
        hover = nil
        trackingPointer = false
        if event.keyCode == 48, !tabOrder.isEmpty {
            let step = event.modifierFlags.contains(.shift) ? -1 : 1
            let index = focus.flatMap { tabOrder.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
            focus = tabOrder[(index + step + tabOrder.count) % tabOrder.count]
            return true
        }
        guard
              case .action(let id) = focus,
              let index = items.firstIndex(where: { $0.id == id }) else { return false }
        switch event.keyCode {
        case 125:
            focus = .action(items[(index + 1) % items.count].id)
        case 126:
            focus = .action(items[(index + items.count - 1) % items.count].id)
        case 36, 76, 49:
            onCommand(items[index].action)
        default:
            return false
        }
        return true
    }
}

@MainActor
private struct ModeSelectionOptions {
    let state: CaptureModeDockState
    let onAction: (QuickCaptureSwitchAction) -> Void

    var aspectPicker: some View {
        Picker(L10n.t("选区比例", "Aspect Ratio"), selection: Binding(
            get: { state.selectionAspect }, set: { onAction(.selectionAspect($0)) }
        )) {
            ForEach(CaptureSelectionAspect.allCases, id: \.self) { aspect in
                Text(aspect.title).tag(aspect)
            }
        }
    }

    var snappingToggle: some View {
        Toggle(L10n.t("吸附窗口边缘", "Snap to Window Edges"), isOn: Binding(
            get: { state.selectionSnapping }, set: { onAction(.selectionSnapping($0)) }
        ))
    }
}

private struct ModeSection: Identifiable {
    enum Content {
        case actions([ModeItem])
        case selectionOptions
    }

    let title: String
    let content: Content
    var id: String { title }

    init(_ title: String, _ content: Content) {
        self.title = title
        self.content = content
    }
}

private struct ModeItem: Identifiable {
    let title: String
    let symbol: String
    let action: QuickCaptureSwitchAction
    var id: String { title }

    init(_ title: String, _ symbol: String, _ action: QuickCaptureSwitchAction) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }
}

private struct ModeMenuButtonStyle: ButtonStyle {
    let active: Bool
    let selection: Namespace.ID
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return configuration.label
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 10)
            .contentShape(shape)
            .background {
                if active {
                    Group {
                        if AirGlassRuntime.shared.isLiquidGlassActive, #available(macOS 26.0, *) {
                            Color.clear
                                .glassEffect(.clear.interactive(), in: shape)
                                .overlay { shape.strokeBorder(AirTheme.glassRim(scheme), lineWidth: 0.85) }
                        } else {
                            shape.fill(Color.primary.opacity(0.14))
                        }
                    }
                    .matchedGeometryEffect(id: "menu-highlight", in: selection)
                    .allowsHitTesting(false)
                }
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : AirTheme.quickSpring, value: active)
    }
}
