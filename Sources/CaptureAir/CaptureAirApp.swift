import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class CaptureAirDelegate: NSObject, NSApplicationDelegate {
    let controller = CaptureController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.desktopIcons.restoreIfLeftHiddenFromPreviousRun()
        controller.preferences.applyAppearance()
        installStandardEditMenu()
        controller.shortcuts.start { [weak controller] in controller?.handleShortcut($0) }
        controller.showOnboardingIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.desktopIcons.restoreImmediatelyOnTerminate()
        controller.shortcuts.stop()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        controller.handleScreenChange()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !controller.isCapturing { controller.showSettings() }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Installs a minimal Edit menu so ⌘C/⌘V/⌘X/⌘A/⌘Z work inside text fields and save panels in an LSUIElement app.
    private func installStandardEditMenu() {
        let mainMenu = NSApp.mainMenu ?? NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }
}

@main
struct CaptureAirApp: App {
    @NSApplicationDelegateAdaptor(CaptureAirDelegate.self) private var delegate

    var body: some Scene {
        let symbol = delegate.controller.isRecording ? "record.circle.fill"
            : delegate.controller.isScrolling ? "scroll"
            : delegate.controller.isWhiteboardActive ? "scribble.variable"
            : delegate.controller.isMirrorActive ? "rectangle.on.rectangle" : "viewfinder"
        MenuBarExtra {
            CaptureMenu(controller: delegate.controller)
        } label: {
            Image(nsImage: MenuBarIconCache.fixedTemplateIcon(symbolName: symbol))
                .accessibilityLabel("拾屏")
        }
    }
}

/// Renders SF Symbols into a constant 20×18 pt template NSImage so macOS's
/// NSStatusItem never changes width and shifts neighboring menu bar icons.
@MainActor
private enum MenuBarIconCache {
    private static var cache: [String: NSImage] = [:]

    static func fixedTemplateIcon(symbolName: String) -> NSImage {
        if let cached = cache[symbolName] { return cached }
        let canvas = NSSize(width: 20, height: 18)
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: "拾屏")?
            .withSymbolConfiguration(config)

        let image = NSImage(size: canvas, flipped: false) { rect in
            guard let symbolImage else { return false }
            let src = symbolImage.size
            let scale = min((rect.width - 2) / max(src.width, 1), (rect.height - 2) / max(src.height, 1), 1.0)
            let drawSize = NSSize(width: src.width * scale, height: src.height * scale)
            let origin = NSPoint(
                x: ((rect.width - drawSize.width) / 2).rounded(),
                y: ((rect.height - drawSize.height) / 2).rounded()
            )
            symbolImage.draw(in: NSRect(origin: origin, size: drawSize))
            return true
        }
        image.isTemplate = true
        cache[symbolName] = image
        return image
    }
}

private struct CaptureMenu: View {
    let controller: CaptureController

    var body: some View {
        if controller.isScrolling {
            Button("完成当前长截图") { controller.completeScrollFromMenu() }
            Button("取消当前长截图") { controller.cancelScrollFromMenu() }
            Divider()
        }

        if controller.isRecording {
            Button(controller.isRecordingPaused ? "恢复录制" : "暂停录制") { controller.toggleRecordingPauseFromMenu() }
            if controller.isRecordingMP4 {
                Button(controller.isRecordingSystemAudioOn ? "静音系统声音" : "开启系统声音") {
                    controller.toggleRecordingSystemAudioFromMenu()
                }
                if #available(macOS 15.0, *) {
                    Button(controller.isRecordingMicrophoneOn ? "静音麦克风" : "开启麦克风") {
                        controller.toggleRecordingMicrophoneFromMenu()
                    }
                }
            }
            Button(controller.isRecordingMouseTrailOn ? "关闭鼠标轨迹" : "开启鼠标轨迹") {
                controller.toggleRecordingMouseTrailFromMenu()
            }
            Button("添加步骤标记 (⌥⇧M)") { controller.addRecordingMarkerFromMenu() }
            Button("停止录制并交付") { controller.stopRecordingFromMenu() }
            Button("取消录制") { controller.cancelRecordingFromMenu() }
            Divider()
        }

        if let sec = controller.countdownSeconds {
            Button("取消延时截图（剩余 \(sec) 秒）") { controller.cancelDelay() }
            Divider()
        }

        if controller.isWhiteboardActive {
            Button(controller.whiteboard.state.isClickThrough ? "画板：恢复绘制模式" : "画板：切回桌面操作") {
                controller.whiteboard.toggleClickThrough()
            }
            Button("退出演示画板") { controller.toggleWhiteboard() }
            Divider()
        }

        if controller.isMirrorActive {
            Button("关闭实时镜像") { controller.stopMirror() }
            Divider()
        }

        if controller.desktopIcons.isHiddenByApp {
            Button("● 桌面图标已隐藏（点击立即恢复）") {
                controller.desktopIcons.toggleManualHide()
            }
            Divider()
        }

        if let kit = controller.activeProjectKit {
            Button("● 正在采集：\(kit.name)（\(kit.itemCount) 项）") {
                controller.openLibrary(tab: .projectKits)
            }
            Button("暂停 / 结束本次物料采集") {
                controller.activateProjectKit(nil)
            }
            Divider()
        }

        Group {
            ForEach([ShortcutAction.region, .window, .scrolling, .silentOCR], id: \.self) { action in
                Button(controller.shortcuts.unavailable.contains(action) ? action.title :
                    "\(action.title)    \(controller.shortcuts.hint(for: action))"
                ) {
                    controller.handleShortcut(action)
                }
            }
            Button("重用上次选区    \(controller.shortcuts.hint(for: .reuseLastSelection))") { controller.startReuseLastSelection() }
                .disabled(!controller.canReuseLastSelection())

            Menu("全屏与延时截图") {
                Button("立即全屏截图") { controller.start(.fullScreen) }
                Divider()
                Button("3 秒后 · 区域截图") { controller.startDelayed(.region, seconds: 3) }
                Button("5 秒后 · 区域截图") { controller.startDelayed(.region, seconds: 5) }
                Divider()
                Button("3 秒后 · 窗口截图") { controller.startDelayed(.window, seconds: 3) }
                Button("5 秒后 · 全屏截图") { controller.startDelayed(.fullScreen, seconds: 5) }
            }
        }
        .disabled(controller.isCapturing || controller.isRecording)

        Divider()

        Menu("屏幕录制与 GIF") {
            Button("区域录屏 (MP4)…") { controller.start(.recordRegion) }
            Button("录制指定窗口 (MP4)…") { controller.start(.recordWindow) }
            Button("全屏录屏 (MP4)…") { controller.start(.recordFullScreen) }
            Divider()
            Button("录制区域 GIF 动图…") { controller.start(.recordGIF) }
            Button("录制指定窗口 GIF…") { controller.start(.recordWindowGIF) }
        }
        .disabled(controller.isCapturing || controller.isRecording)

        Button("剪贴板悬浮窗    \(controller.shortcuts.hint(for: .clipboardPanel))") {
            controller.toggleClipboardFloatingPanel()
        }
        Button("剪贴板图片一键贴图    \(controller.shortcuts.hint(for: .pinClipboard))") {
            controller.pinImageFromClipboard()
        }

        Divider()

        Menu("效率工具与演示") {
            Button("打开图片编辑…") { controller.openImageFile() }
            Button("快捷翻译…") { controller.openQuickTranslate() }
            Divider()
            Button("屏幕取色") { controller.start(.colorPicker) }
                .disabled(controller.isCapturing || controller.isRecording)
            Button("像素测量") { controller.start(.measure) }
                .disabled(controller.isCapturing || controller.isRecording)
            Divider()
            Button(controller.isWhiteboardActive ? "退出演示画板" : "开启屏幕画板    \(controller.shortcuts.hint(for: .whiteboard))") {
                controller.toggleWhiteboard()
            }
            Button(controller.desktopIcons.isHiddenByApp ? "恢复显示桌面图标" : "临时隐藏桌面图标（清洁桌面）") {
                controller.desktopIcons.toggleManualHide()
            }
            Button("实时区域镜像…") { controller.start(.mirrorRegion) }
                .disabled(controller.isCapturing || controller.isRecording || controller.isMirrorActive)
            Button("实时窗口镜像…") { controller.start(.mirrorWindow) }
                .disabled(controller.isCapturing || controller.isRecording || controller.isMirrorActive)
            Divider()
            Button("AI 助手面板…") { controller.openAIPanel() }
            Button("超级动作编排…") { controller.openSuperActions() }
        }

        Menu("项目物料集") {
            Button("新建并开始采集…") { controller.promptCreateProjectKit() }
            Button("打开项目物料集工作台…") { controller.openLibrary(tab: .projectKits) }
            if controller.activeProjectKit != nil {
                Button("暂停 / 结束当前采集") { controller.activateProjectKit(nil) }
            }
            if !controller.recentProjectKits.isEmpty {
                Divider()
                ForEach(controller.recentProjectKits.prefix(8)) { kit in
                    let isActive = controller.activeProjectKit?.id == kit.id
                    Button(isActive ? "✓ \(kit.name)（\(kit.itemCount) 项 · 采集中）" : "\(kit.name)（\(kit.itemCount) 项）") {
                        controller.activateProjectKit(isActive ? nil : kit.id)
                    }
                }
            }
        }

        Menu("资料库与置顶贴图") {
            Button("资料库与历史…") { controller.openLibrary(tab: .history) }
                .keyboardShortcut("l", modifiers: .command)
            Button("剪贴板历史…") { controller.openLibrary(tab: .clipboard) }
            Button("晾衣架…") { controller.openLibrary(tab: .stash) }
            Divider()
            Button("显示全部置顶贴图 (\(controller.pins.pinCount))") { controller.pins.showAll() }
                .disabled(controller.pins.pinCount == 0)
            if controller.pins.ghostCount > 0 {
                Button("恢复鼠标穿透贴图 (\(controller.pins.ghostCount))") { controller.pins.restoreAllGhostPins() }
            }
            Button("关闭全部置顶贴图") { controller.pins.closeAll() }
                .disabled(controller.pins.pinCount == 0)
        }

        Divider()

        Button("设置…") { controller.showSettings() }
            .keyboardShortcut(",", modifiers: .command)
        Menu("上手引导与权限") {
            Button("新手上手指南…") { controller.showOnboarding() }
            Button("屏幕录制权限…") { controller.openPermissionSettings() }
        }

        Divider()

        Button("退出拾屏") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case capture
    case shortcuts
    case export
    case library

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .capture: return "捕捉与录屏"
        case .shortcuts: return "快捷键"
        case .export: return "导出与命名"
        case .library: return "资料库与隐私"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "外观主题、开机启动、角落拖拽浮窗与取色偏好"
        case .capture: return "模式切换条布局、多屏截取与录屏默认音轨设置"
        case .shortcuts: return "自定义全局呼出热键与常用画布编辑快捷键"
        case .export: return "Retina 分辨率缩放、自动保存位置与文件命名模板"
        case .library: return "本地历史存储策略、剪贴板隐私保护与系统权限"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .capture: return "viewfinder"
        case .shortcuts: return "command"
        case .export: return "square.and.arrow.up.fill"
        case .library: return "lock.shield.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .general: return Color(red: 0.36, green: 0.42, blue: 0.52)
        case .capture: return Color(red: 0.08, green: 0.46, blue: 0.92)
        case .shortcuts: return Color(red: 0.48, green: 0.34, blue: 0.88)
        case .export: return Color(red: 0.08, green: 0.62, blue: 0.44)
        case .library: return Color(red: 0.86, green: 0.46, blue: 0.12)
        }
    }
}

struct CaptureSettings: View {
    @Bindable var preferences: AppPreferences
    let shortcuts: Shortcuts
    let openPermissions: () -> Void
    let onClipboardToggle: () -> Void

    @State private var selectedSection: SettingsSection = .general
    @Environment(\.colorScheme) private var scheme

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detailPane
        }
        .frame(width: 740, height: 560)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.12, green: 0.48, blue: 0.96), Color(red: 0.24, green: 0.66, blue: 1.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 34, height: 34)
                    Image(systemName: "viewfinder")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("拾屏")
                        .font(.system(size: 14.5, weight: .bold))
                    Text("v\(appVersion) · 原生离线")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 6)

            VStack(spacing: 3) {
                ForEach(SettingsSection.allCases) { section in
                    let active = selectedSection == section
                    Button {
                        withAnimation(AirTheme.quickSpring) {
                            selectedSection = section
                        }
                    } label: {
                        HStack(spacing: 9) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(section.badgeColor)
                                    .frame(width: 22, height: 22)
                                Image(systemName: section.symbol)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                            Text(section.title)
                                .font(.system(size: 13, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? .primary : .secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            active
                                ? (scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.065))
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)

            Spacer()

            let hasScreenPerm = CGPreflightScreenCaptureAccess()
            Button(action: openPermissions) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(hasScreenPerm ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(hasScreenPerm ? "屏幕录制已授权" : "未授权 · 点击前往")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(hasScreenPerm ? .secondary : AirTheme.adaptiveAmber)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .frame(width: 196)
        .background(.regularMaterial)
    }

    private var detailPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedSection.title)
                        .font(.system(size: 18, weight: .bold))
                    Text(selectedSection.subtitle)
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 2)

                switch selectedSection {
                case .general: generalTab
                case .capture: captureTab
                case .shortcuts: shortcutsTab
                case .export: exportTab
                case .library: libraryTab
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var generalTab: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: "外观与启动", icon: "paintbrush") {
                settingsRow("应用外观") {
                    Picker("应用外观", selection: $preferences.appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
                Divider()
                Toggle("登录 macOS 时自动启动拾屏", isOn: $preferences.launchAtLogin)
                    .font(AirType.rowTitle)
                if let err = preferences.loginItemError {
                    Text(err).font(AirType.caption).foregroundStyle(AirTheme.adaptiveAmber)
                }
                Divider()
                Toggle("截图完成后显示角落快捷拖拽浮窗", isOn: $preferences.quickOverlayEnabled)
                    .font(AirType.rowTitle)
            }

            AirInspectorSection(title: "屏幕取色偏好", icon: "eyedropper") {
                settingsRow("默认复制颜色格式") {
                    Picker("默认复制颜色格式", selection: $preferences.colorFormat) {
                        ForEach(ColorCopyFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }
            }
        }
    }

    private var captureTab: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: "截图模式切换条与多屏", icon: "dock.rectangle") {
                Toggle("截图时显示快捷模式切换条", isOn: $preferences.showCaptureModeDock)
                    .font(AirType.rowTitle)

                if preferences.showCaptureModeDock {
                    Divider()
                    settingsRow("默认停靠位置") {
                        Picker("默认停靠位置", selection: $preferences.captureModeDockPosition) {
                            ForEach(CaptureModeDockPosition.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 200)
                    }
                    Divider()
                    HStack {
                        Toggle("记住手动拖动后的位置", isOn: $preferences.captureModeDockRememberDrag)
                            .font(AirType.rowTitle)
                        Spacer()
                        if preferences.hasCustomModeDockOrigin {
                            Button("恢复默认位置") {
                                preferences.resetCaptureModeDockCustomPosition()
                            }
                            .controlSize(.small)
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("主切换条显示的模式（取消勾选后自动收纳进「更多 ▾」）")
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 14) {
                            ForEach(QuickCaptureTab.allCases) { tab in
                                Toggle(tab.title, isOn: Binding(
                                    get: { preferences.isDockTabVisible(tab) },
                                    set: { preferences.setDockTab(tab, visible: $0) }
                                ))
                                .toggleStyle(.checkbox)
                                .font(AirType.control)
                            }
                        }
                    }
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "display.2")
                        .foregroundStyle(AirTheme.glacialBlue)
                    Text("已自动支持多屏同步冻结与跨屏拖选拼接（自动对齐 Retina 与外接屏 DPI）")
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
            }

            AirInspectorSection(title: "屏幕录制默认项", icon: "record.circle") {
                Toggle("默认录制系统声音", isOn: $preferences.recordSystemAudio)
                    .font(AirType.rowTitle)
                if #available(macOS 15.0, *) {
                    Divider()
                    Toggle("默认录制麦克风旁白", isOn: $preferences.recordMicrophone)
                        .font(AirType.rowTitle)
                    if preferences.recordMicrophone {
                        let mics = AudioInputDevice.availableMicrophones()
                        settingsRow("默认麦克风设备") {
                            Picker("默认麦克风设备", selection: $preferences.recordMicrophoneDeviceID) {
                                Text("跟随系统默认").tag("")
                                ForEach(mics) { mic in
                                    Text(mic.name).tag(mic.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 210)
                        }
                    }
                }
                Divider()
                Toggle("默认显示鼠标移动轨迹", isOn: $preferences.recordShowMouseTrail)
                    .font(AirType.rowTitle)
                Divider()
                Toggle("默认显示鼠标点击波纹", isOn: $preferences.recordShowClickRipple)
                    .font(AirType.rowTitle)
                Divider()
                Toggle("默认显示快捷键按键提示（仅组合键与功能键）", isOn: $preferences.recordShowKeystrokes)
                    .font(AirType.rowTitle)
                Divider()
                Toggle("默认开启摄像头圆形画中画", isOn: $preferences.recordShowWebcam)
                    .font(AirType.rowTitle)
                Divider()
                Toggle("录制期间自动隐藏桌面图标（停录自动恢复）", isOn: $preferences.recordHideDesktopIcons)
                    .font(AirType.rowTitle)
            }
        }
    }

    private var shortcutsTab: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: "全局截图快捷键", icon: "command") {
                ForEach(Array(ShortcutAction.allCases.enumerated()), id: \.element) { idx, action in
                    if idx > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(action.title).font(AirType.rowTitle)
                            Spacer()
                            AirKeycap(text: "⌥⇧")
                            Picker("", selection: Binding(
                                get: { shortcuts.key(for: action) },
                                set: { shortcuts.change(action, to: $0) }
                            )) {
                                ForEach(Shortcuts.keys, id: \.self) { key in
                                    Text(key).tag(key)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 72)
                        }
                        if shortcuts.unavailable.contains(action) {
                            Text("\(shortcuts.hint(for: action)) 已被其他应用占用，请更换按键。")
                                .foregroundStyle(.orange)
                                .font(AirType.caption)
                        }
                    }
                }
                if let feedback = shortcuts.feedback {
                    Divider()
                    Label(feedback, systemImage: "exclamationmark.circle")
                        .font(AirType.caption)
                        .foregroundStyle(.orange)
                }
            }

            AirInspectorSection(title: "常用画布与编辑器快捷键", icon: "keyboard") {
                shortcutHintRow("确认复制并完成截图", keys: "Return  /  ⌘C")
                Divider()
                shortcutHintRow("区域 / 窗口快速切换", keys: "Space")
                Divider()
                shortcutHintRow("微调选区或标注位置（+Shift 10px）", keys: "← ↑ → ↓")
                Divider()
                shortcutHintRow("逐像素调整选区大小（+Shift 10px）", keys: "⌥ + 方向键")
                Divider()
                shortcutHintRow("按住拖动任意标注（不切工具）", keys: "⌥ + 拖动")
                Divider()
                shortcutHintRow("原地修改已有文字 / 批注标签", keys: "双击文字")
                Divider()
                shortcutHintRow("快速保存 / 另存为 / 打开编辑器", keys: "⌘S  /  ⇧⌘S  /  ⌘E")
                Divider()
                shortcutHintRow("撤销 / 重做 / 删除标注或重划选区", keys: "⌘Z  /  ⇧⌘Z  /  Delete")
                Divider()
                shortcutHintRow("录屏中添加步骤标记", keys: "⌥⇧M")
            }
        }
    }

    private func shortcutHintRow(_ label: String, keys: String) -> some View {
        HStack {
            Text(label).font(AirType.rowTitle).foregroundStyle(.secondary)
            Spacer()
            AirKeycap(text: keys)
        }
    }

    private var exportTab: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: "Retina 分辨率缩放", icon: "display") {
                settingsRow("复制默认缩放") {
                    Picker("复制默认缩放", selection: $preferences.copyScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
                Divider()
                settingsRow("保存默认缩放") {
                    Picker("保存默认缩放", selection: $preferences.saveScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
                Divider()
                Toggle("复制截图时同时快速保存到预设目录", isOn: $preferences.copyAlsoSaves)
                    .font(AirType.rowTitle)
            }

            AirInspectorSection(title: "快速保存位置与命名", icon: "folder") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("文件命名模板").font(AirType.rowTitle)
                    TextField("命名模板", text: $preferences.filenameTemplate)
                        .textFieldStyle(.roundedBorder)
                    Text("可用占位符：{date} 日期、{time} 时间、{app} 来源应用名")
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                Divider()
                settingsRow("保存目录") {
                    HStack(spacing: 8) {
                        Text(preferences.quickSaveDirectoryURL.lastPathComponent)
                            .font(AirType.control)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Button("更改目录…") { chooseSaveFolder() }
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private var libraryTab: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: "本地历史与隐私", icon: "tray.full") {
                Toggle("记录截图与录屏历史（默认保留 30 天 / 1 GB）", isOn: $preferences.historyEnabled)
                    .font(AirType.rowTitle)
                Divider()
                Toggle("启用剪贴板历史（默认保留 7 天 / 200 条）", isOn: Binding(
                    get: { preferences.clipboardHistoryEnabled },
                    set: { enabled in
                        preferences.clipboardHistoryEnabled = enabled
                        onClipboardToggle()
                    }
                ))
                .font(AirType.rowTitle)
                Divider()
                Toggle("自动跳过密码管理器敏感 / 临时剪贴板标记", isOn: Binding(
                    get: { preferences.skipSensitiveClipboard },
                    set: { enabled in
                        preferences.skipSensitiveClipboard = enabled
                        onClipboardToggle()
                    }
                ))
                .font(AirType.rowTitle)
                if !preferences.skipSensitiveClipboard {
                    Text("已关闭敏感过滤：密码管理器或一次性验证码可能会被记录到本地剪贴板历史，请按需使用。")
                        .font(AirType.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                }
            }

            AirInspectorSection(title: "系统权限管理", icon: "checkmark.shield") {
                settingsRow("屏幕录制与系统录音") {
                    Button("打开系统设置…", action: openPermissions)
                        .controlSize(.small)
                }
                Divider()
                settingsRow("辅助功能（剪贴板双击直粘光标处）") {
                    Button("打开系统设置…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func settingsRow<Content: View>(_ label: String, @ViewBuilder trailing: () -> Content) -> some View {
        HStack {
            Text(label).font(AirType.rowTitle)
            Spacer()
            trailing()
        }
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择快速保存文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = preferences.quickSaveDirectoryURL
        if AirTheme.runModalDialog(panel) == .OK, let url = panel.url {
            preferences.quickSaveDirectoryPath = url.path
        }
    }
}
