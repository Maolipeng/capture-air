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
        controller.flushScreenshotArchive()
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
        let editMenu = NSMenu(title: L10n.t("编辑", "Edit"))
        editMenu.addItem(withTitle: L10n.t("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L10n.t("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }
}

@main
struct CaptureAirApp: App {
    @NSApplicationDelegateAdaptor(CaptureAirDelegate.self) private var delegate

    var body: some Scene {
        let symbol = delegate.controller.recording.isActive ? "record.circle.fill"
            : delegate.controller.isScrolling ? "scroll"
            : delegate.controller.isWhiteboardActive ? "scribble.variable"
            : delegate.controller.isMirrorActive ? "rectangle.on.rectangle" : "viewfinder"
        MenuBarExtra {
            CaptureMenu(controller: delegate.controller)
        } label: {
            Image(nsImage: MenuBarIconCache.fixedTemplateIcon(symbolName: symbol))
                .accessibilityLabel(L10n.appName)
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
        let symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: L10n.appName)?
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
            Button(L10n.t("完成当前长截图", "Finish Scrolling Capture")) { controller.completeScrollFromMenu() }
            Button(L10n.t("取消当前长截图", "Cancel Scrolling Capture")) { controller.cancelScrollFromMenu() }
            Divider()
        }

        if controller.recording.isActive {
            Button(controller.recording.isPaused ? L10n.t("恢复录制", "Resume Recording") : L10n.t("暂停录制", "Pause Recording")) { controller.recording.togglePause() }
            if controller.recording.isMP4 {
                Button(controller.recording.isSystemAudioOn ? L10n.t("静音系统声音", "Mute System Audio") : L10n.t("开启系统声音", "Unmute System Audio")) {
                    controller.recording.toggleSystemAudio()
                }
                if #available(macOS 15.0, *) {
                    Button(controller.recording.isMicrophoneOn ? L10n.t("静音麦克风", "Mute Microphone") : L10n.t("开启麦克风", "Unmute Microphone")) {
                        controller.recording.toggleMicrophone()
                    }
                }
            }
            Button(controller.recording.isMouseTrailOn ? L10n.t("关闭鼠标轨迹", "Hide Mouse Trail") : L10n.t("开启鼠标轨迹", "Show Mouse Trail")) {
                controller.recording.toggleMouseTrail()
            }
            Button(L10n.t("添加步骤标记 (⌥⇧M)", "Add Step Marker (⌥⇧M)")) { controller.recording.addStepMarker() }
            Button(L10n.t("停止录制并交付", "Stop & Review Recording")) { controller.recording.stopAndDeliver() }
            Button(L10n.t("取消录制", "Cancel Recording")) { controller.recording.cancel() }
            Divider()
        }

        if let sec = controller.feedback.countdownSeconds {
            Button(L10n.t("取消延时截图（剩余 \(sec) 秒）", "Cancel Delayed Capture (\(sec)s left)")) { controller.cancelDelay() }
            Divider()
        }

        if controller.isWhiteboardActive {
            Button(controller.whiteboard.state.isClickThrough ? L10n.t("画板：恢复绘制模式", "Whiteboard: Resume Drawing") : L10n.t("画板：切回桌面操作", "Whiteboard: Click-Through Desktop")) {
                controller.whiteboard.toggleClickThrough()
            }
            Button(L10n.t("退出演示画板", "Close Whiteboard")) { controller.toggleWhiteboard() }
            Divider()
        }

        if controller.isMirrorActive {
            Button(L10n.t("关闭实时镜像", "Stop Live Mirror")) { controller.stopMirror() }
            Divider()
        }

        if controller.desktopIcons.isHiddenByApp {
            Button(L10n.t("● 桌面图标已隐藏（点击立即恢复）", "● Desktop Icons Hidden (Click to Restore)")) {
                controller.desktopIcons.toggleManualHide()
            }
            Divider()
        }

        if let kit = controller.activeProjectKit {
            Button(L10n.t("● 正在采集：\(kit.name)（\(kit.itemCount) 项）", "● Collecting: \(kit.name) (\(kit.itemCount) items)")) {
                controller.openLibrary(tab: .projectKits)
            }
            Button(L10n.t("暂停 / 结束本次物料采集", "Stop Collecting to Kit")) {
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
            Button(L10n.t("重用上次选区    \(controller.shortcuts.hint(for: .reuseLastSelection))", "Reuse Last Area    \(controller.shortcuts.hint(for: .reuseLastSelection))")) { controller.startReuseLastSelection() }
                .disabled(!controller.canReuseLastSelection())

            Menu(L10n.t("全屏与延时截图", "Full Screen & Delayed")) {
                Button(L10n.t("立即全屏截图", "Capture Full Screen")) { controller.start(.fullScreen) }
                Divider()
                Button(L10n.t("3 秒后 · 区域截图", "Area in 3s")) { controller.startDelayed(.region, seconds: 3) }
                Button(L10n.t("5 秒后 · 区域截图", "Area in 5s")) { controller.startDelayed(.region, seconds: 5) }
                Divider()
                Button(L10n.t("3 秒后 · 窗口截图", "Window in 3s")) { controller.startDelayed(.window, seconds: 3) }
                Button(L10n.t("5 秒后 · 全屏截图", "Full Screen in 5s")) { controller.startDelayed(.fullScreen, seconds: 5) }
            }
        }
        .disabled(controller.isCapturing || controller.recording.isActive)

        Divider()

        Menu(L10n.t("屏幕录制与 GIF", "Screen Recording & GIF")) {
            Button(L10n.t("区域录屏 (MP4)…", "Record Area (MP4)…")) { controller.start(.recordRegion) }
            Button(L10n.t("录制指定窗口 (MP4)…", "Record Window (MP4)…")) { controller.start(.recordWindow) }
            Button(L10n.t("全屏录屏 (MP4)…", "Record Full Screen (MP4)…")) { controller.start(.recordFullScreen) }
            Button(L10n.t("录制上次选区 (MP4)…", "Record Last Area (MP4)…")) { controller.recordLastSelection(format: .mp4) }
                .disabled(!controller.canReuseLastSelection(forRecording: true))
            Divider()
            Button(L10n.t("录制区域 GIF 动图…", "Record Area (GIF)…")) { controller.start(.recordGIF) }
            Button(L10n.t("录制指定窗口 GIF…", "Record Window (GIF)…")) { controller.start(.recordWindowGIF) }
            Button(L10n.t("录制上次选区 (GIF)…", "Record Last Area (GIF)…")) { controller.recordLastSelection(format: .gif) }
                .disabled(!controller.canReuseLastSelection(forRecording: true))
        }
        .disabled(controller.isCapturing || controller.recording.isActive)

        Button(L10n.t("剪贴板悬浮窗    \(controller.shortcuts.hint(for: .clipboardPanel))", "Clipboard Panel    \(controller.shortcuts.hint(for: .clipboardPanel))")) {
            controller.toggleClipboardFloatingPanel()
        }
        Button(L10n.t("剪贴板图片一键贴图    \(controller.shortcuts.hint(for: .pinClipboard))", "Pin Image from Clipboard    \(controller.shortcuts.hint(for: .pinClipboard))")) {
            controller.pinImageFromClipboard()
        }

        Divider()

        Menu(L10n.t("效率工具与演示", "Tools & Presentation")) {
            Button(L10n.t("打开图片编辑…", "Open Image in Editor…")) { controller.openImageFile() }
            Button(L10n.t("快捷翻译…", "Quick Translate…")) { controller.openQuickTranslate() }
            Divider()
            Button(L10n.t("屏幕取色", "Color Picker")) { controller.start(.colorPicker) }
                .disabled(controller.isCapturing || controller.recording.isActive)
            Button(L10n.t("像素测量", "Pixel Ruler")) { controller.start(.measure) }
                .disabled(controller.isCapturing || controller.recording.isActive)
            Divider()
            Button(controller.isWhiteboardActive ? L10n.t("退出演示画板", "Close Whiteboard") : L10n.t("开启屏幕画板    \(controller.shortcuts.hint(for: .whiteboard))", "Screen Whiteboard    \(controller.shortcuts.hint(for: .whiteboard))")) {
                controller.toggleWhiteboard()
            }
            Button(controller.desktopIcons.isHiddenByApp ? L10n.t("恢复显示桌面图标", "Show Desktop Icons") : L10n.t("临时隐藏桌面图标（清洁桌面）", "Hide Desktop Icons")) {
                controller.desktopIcons.toggleManualHide()
            }
            Button(L10n.t("实时区域镜像…", "Live Area Mirror…")) { controller.start(.mirrorRegion) }
                .disabled(controller.isCapturing || controller.recording.isActive || controller.isMirrorActive)
            Button(L10n.t("实时窗口镜像…", "Live Window Mirror…")) { controller.start(.mirrorWindow) }
                .disabled(controller.isCapturing || controller.recording.isActive || controller.isMirrorActive)
            Divider()
            Button(L10n.t("AI 助手面板…", "AI Assistant…")) { controller.openAIPanel() }
            Button(L10n.t("超级动作编排…", "Super Actions…")) { controller.openSuperActions() }
        }

        Menu(L10n.t("项目物料集", "Project Kits")) {
            Button(L10n.t("新建并开始采集…", "New Kit & Start Collecting…")) { controller.promptCreateProjectKit() }
            Button(L10n.t("打开项目物料集工作台…", "Open Project Kits…")) { controller.openLibrary(tab: .projectKits) }
            if controller.activeProjectKit != nil {
                Button(L10n.t("暂停 / 结束当前采集", "Stop Collecting")) { controller.activateProjectKit(nil) }
            }
            if !controller.recentProjectKits.isEmpty {
                Divider()
                ForEach(controller.recentProjectKits.prefix(8)) { kit in
                    let isActive = controller.activeProjectKit?.id == kit.id
                    Button(isActive
                        ? L10n.t("✓ \(kit.name)（\(kit.itemCount) 项 · 采集中）", "✓ \(kit.name) (\(kit.itemCount) · Active)")
                        : L10n.t("\(kit.name)（\(kit.itemCount) 项）", "\(kit.name) (\(kit.itemCount))")
                    ) {
                        controller.activateProjectKit(isActive ? nil : kit.id)
                    }
                }
            }
        }

        Menu(L10n.t("资料库与置顶贴图", "Library & Pins")) {
            Button(L10n.t("资料库与历史…", "Library & History…")) { controller.openLibrary(tab: .history) }
                .keyboardShortcut("l", modifiers: .command)
            Button(L10n.t("剪贴板历史…", "Clipboard History…")) { controller.openLibrary(tab: .clipboard) }
            Button(L10n.t("晾衣架…", "Stash…")) { controller.openLibrary(tab: .stash) }
            Divider()
            Button(L10n.t("显示全部置顶贴图 (\(controller.pins.pinCount))", "Show All Pins (\(controller.pins.pinCount))")) { controller.pins.showAll() }
                .disabled(controller.pins.pinCount == 0)
            if controller.pins.ghostCount > 0 {
                Button(L10n.t("恢复鼠标穿透贴图 (\(controller.pins.ghostCount))", "Restore Ghost Pins (\(controller.pins.ghostCount))")) { controller.pins.restoreAllGhostPins() }
            }
            Button(L10n.t("关闭全部置顶贴图", "Close All Pins")) { controller.pins.closeAll() }
                .disabled(controller.pins.pinCount == 0)
        }

        Divider()

        Button(L10n.t("设置…", "Settings…")) { controller.showSettings() }
            .keyboardShortcut(",", modifiers: .command)
        Menu(L10n.t("上手引导与权限", "Guide & Permissions")) {
            Button(L10n.t("新手上手指南…", "Quick Start Guide…")) { controller.showOnboarding() }
            Button(L10n.t("屏幕录制权限…", "Screen Recording Permission…")) { controller.openPermissionSettings() }
        }

        Divider()

        Button(L10n.t("退出拾屏", "Quit Capture Air")) { NSApp.terminate(nil) }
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
        case .general: return L10n.t("通用", "General")
        case .capture: return L10n.t("捕捉与录屏", "Capture & Record")
        case .shortcuts: return L10n.t("快捷键", "Shortcuts")
        case .export: return L10n.t("导出与命名", "Export & Naming")
        case .library: return L10n.t("资料库与隐私", "Library & Privacy")
        }
    }

    var subtitle: String {
        switch self {
        case .general: return L10n.t("外观、语言、开机启动、角落拖拽浮窗与取色偏好", "Appearance, language, login startup, quick overlay, and color picker")
        case .capture: return L10n.t("模式切换条布局、多屏截取与录屏默认音轨设置", "Mode bar layout, multi-display capture, and recording defaults")
        case .shortcuts: return L10n.t("自定义全局呼出热键与常用画布编辑快捷键", "Customize global hotkeys and canvas editing shortcuts")
        case .export: return L10n.t("Retina 分辨率缩放、自动保存位置与文件命名模板", "Retina export scale, quick-save folder, and filename template")
        case .library: return L10n.t("本地历史存储策略、剪贴板隐私保护与系统权限", "Local history storage, clipboard privacy, and system permissions")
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
    @State private var initialLanguage: AppLanguage = L10n.currentOverride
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
        .frame(width: 760, height: 570)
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
                    Text(L10n.appName)
                        .font(.system(size: 14.5, weight: .bold))
                    Text(L10n.t("v\(appVersion) · 原生离线", "v\(appVersion) · Native Offline"))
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
                    Text(hasScreenPerm ? L10n.t("屏幕录制已授权", "Screen Access Granted") : L10n.t("未授权 · 点击前往", "Permission Needed"))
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
        .frame(width: 208)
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
            AirInspectorSection(title: L10n.t("外观、语言与启动", "Appearance, Language & Startup"), icon: "paintbrush") {
                settingsRow(L10n.t("应用外观", "Appearance")) {
                    Picker(L10n.t("应用外观", "Appearance"), selection: $preferences.appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }
                Divider()
                settingsRow(L10n.t("界面语言", "Language")) {
                    Picker(L10n.t("界面语言", "Language"), selection: $preferences.appLanguage) {
                        ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }
                if preferences.appLanguage != initialLanguage {
                    HStack(spacing: 8) {
                        Text(L10n.t("切换语言后重启应用即可完全生效。", "Relaunch to apply the new language everywhere."))
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.t("立即重启生效", "Relaunch Now")) {
                            relaunchApp()
                        }
                        .controlSize(.small)
                    }
                }
                Divider()
                Toggle(L10n.t("登录 macOS 时自动启动拾屏", "Launch Capture Air at login"), isOn: $preferences.launchAtLogin)
                    .font(AirType.rowTitle)
                if let err = preferences.loginItemError {
                    Text(err).font(AirType.caption).foregroundStyle(AirTheme.adaptiveAmber)
                }
                Divider()
                Toggle(L10n.t("截图完成后显示角落快捷拖拽浮窗", "Show corner quick-drag overlay after capture"), isOn: $preferences.quickOverlayEnabled)
                    .font(AirType.rowTitle)
            }

            AirInspectorSection(title: L10n.t("屏幕取色偏好", "Color Picker"), icon: "eyedropper") {
                settingsRow(L10n.t("默认复制颜色格式", "Default Copy Format")) {
                    Picker(L10n.t("默认复制颜色格式", "Default Copy Format"), selection: $preferences.colorFormat) {
                        ForEach(ColorCopyFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
            }
        }
    }

    private var captureTab: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("截图模式切换条与多屏", "Mode Bar & Multi-Display"), icon: "dock.rectangle") {
                Toggle(L10n.t("截图时显示快捷模式切换条", "Show quick mode bar while capturing"), isOn: $preferences.showCaptureModeDock)
                    .font(AirType.rowTitle)

                if preferences.showCaptureModeDock {
                    Divider()
                    settingsRow(L10n.t("默认停靠位置", "Default Dock Position")) {
                        Picker(L10n.t("默认停靠位置", "Default Dock Position"), selection: $preferences.captureModeDockPosition) {
                            ForEach(CaptureModeDockPosition.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                    Divider()
                    HStack {
                        Toggle(L10n.t("记住手动拖动后的位置", "Remember dragged position"), isOn: $preferences.captureModeDockRememberDrag)
                            .font(AirType.rowTitle)
                        Spacer()
                        if preferences.hasCustomModeDockOrigin {
                            Button(L10n.t("恢复默认位置", "Reset Position")) {
                                preferences.resetCaptureModeDockCustomPosition()
                            }
                            .controlSize(.small)
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("主切换条显示的模式（取消勾选后自动收纳进「更多 ▾」）", "Primary bar modes (unchecked modes move to the More menu)"))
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
                    Text(L10n.t("已自动支持多屏同步冻结与跨屏拖选拼接（自动对齐 Retina 与外接屏 DPI）", "Multi-display freeze and cross-screen stitching enabled automatically (aligns Retina & external DPI)."))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
            }

            AirInspectorSection(title: L10n.t("屏幕录制默认项", "Recording Defaults"), icon: "record.circle") {
                Toggle(L10n.t("默认录制系统声音", "Record system audio by default"), isOn: $preferences.recordSystemAudio)
                    .font(AirType.rowTitle)
                if #available(macOS 15.0, *) {
                    Divider()
                    Toggle(L10n.t("默认录制麦克风旁白", "Record microphone by default"), isOn: $preferences.recordMicrophone)
                        .font(AirType.rowTitle)
                    if preferences.recordMicrophone {
                        let mics = AudioInputDevice.availableMicrophones()
                        settingsRow(L10n.t("默认麦克风设备", "Default Microphone")) {
                            Picker(L10n.t("默认麦克风设备", "Default Microphone"), selection: $preferences.recordMicrophoneDeviceID) {
                                Text(L10n.t("跟随系统默认", "System Default")).tag("")
                                ForEach(mics) { mic in
                                    Text(mic.name).tag(mic.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                        }
                    }
                }
                Divider()
                Toggle(L10n.t("默认显示鼠标移动轨迹", "Show mouse trail by default"), isOn: $preferences.recordShowMouseTrail)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("默认显示鼠标点击波纹", "Show click ripples by default"), isOn: $preferences.recordShowClickRipple)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("默认显示快捷键按键提示（仅组合键与功能键）", "Show keystroke HUD (shortcuts & function keys)"), isOn: $preferences.recordShowKeystrokes)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("默认开启摄像头圆形画中画", "Show circular webcam overlay by default"), isOn: $preferences.recordShowWebcam)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("录制期间自动隐藏桌面图标（停录自动恢复）", "Hide desktop icons while recording (auto-restores)"), isOn: $preferences.recordHideDesktopIcons)
                    .font(AirType.rowTitle)
            }
        }
    }

    private var shortcutsTab: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("全局截图快捷键", "Global Shortcuts"), icon: "command") {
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
                            Text(L10n.t("\(shortcuts.hint(for: action)) 已被其他应用占用，请更换按键。", "\(shortcuts.hint(for: action)) is already used by another app. Choose another key."))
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

            AirInspectorSection(title: L10n.t("常用画布与编辑器快捷键", "Canvas & Editor Shortcuts"), icon: "keyboard") {
                shortcutHintRow(L10n.t("确认复制并完成截图", "Copy and finish capture"), keys: "Return  /  ⌘C")
                Divider()
                shortcutHintRow(L10n.t("区域 / 窗口快速切换", "Toggle Area / Window mode"), keys: "Space")
                Divider()
                shortcutHintRow(L10n.t("微调选区或标注位置（+Shift 10px）", "Nudge area or layer (+Shift for 10px)"), keys: "← ↑ → ↓")
                Divider()
                shortcutHintRow(L10n.t("逐像素调整选区大小（+Shift 10px）", "Resize selection 1px (+Shift for 10px)"), keys: L10n.t("⌥ + 方向键", "⌥ + Arrows"))
                Divider()
                shortcutHintRow(L10n.t("按住拖动任意标注（不切工具）", "Drag any layer without switching tools"), keys: L10n.t("⌥ + 拖动", "⌥ + Drag"))
                Divider()
                shortcutHintRow(L10n.t("原地修改已有文字 / 批注标签", "Edit text or callout in place"), keys: L10n.t("双击文字", "Double-Click"))
                Divider()
                shortcutHintRow(L10n.t("快速保存 / 另存为 / 打开编辑器", "Quick Save / Save As / Open Editor"), keys: "⌘S  /  ⇧⌘S  /  ⌘E")
                Divider()
                shortcutHintRow(L10n.t("撤销 / 重做 / 删除标注或重划选区", "Undo / Redo / Delete layer or reselect"), keys: "⌘Z  /  ⇧⌘Z  /  Delete")
                Divider()
                shortcutHintRow(L10n.t("录屏中添加步骤标记", "Add step marker while recording"), keys: "⌥⇧M")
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
            AirInspectorSection(title: L10n.t("Retina 分辨率缩放", "Retina Scale"), icon: "display") {
                settingsRow(L10n.t("复制默认缩放", "Default Copy Scale")) {
                    Picker(L10n.t("复制默认缩放", "Default Copy Scale"), selection: $preferences.copyScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                Divider()
                settingsRow(L10n.t("保存默认缩放", "Default Save Scale")) {
                    Picker(L10n.t("保存默认缩放", "Default Save Scale"), selection: $preferences.saveScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                Divider()
                Toggle(L10n.t("复制截图时同时快速保存到预设目录", "Also quick-save to folder when copying"), isOn: $preferences.copyAlsoSaves)
                    .font(AirType.rowTitle)
            }

            AirInspectorSection(title: L10n.t("快速保存位置与命名", "Quick Save Folder & Naming"), icon: "folder") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("文件命名模板", "Filename Template")).font(AirType.rowTitle)
                    TextField(L10n.t("命名模板", "Filename template"), text: $preferences.filenameTemplate)
                        .textFieldStyle(.roundedBorder)
                    Text(L10n.t("可用占位符：{date} 日期、{time} 时间、{app} 来源应用名", "Tokens: {date}, {time}, {app} (source app)"))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                Divider()
                settingsRow(L10n.t("保存目录", "Save Folder")) {
                    HStack(spacing: 8) {
                        Text(preferences.quickSaveDirectoryURL.lastPathComponent)
                            .font(AirType.control)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Button(L10n.t("更改目录…", "Change…")) { chooseSaveFolder() }
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private var libraryTab: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("本地历史与隐私", "Local History & Privacy"), icon: "tray.full") {
                Toggle(L10n.t("记录截图与录屏历史（默认保留 30 天 / 1 GB）", "Keep capture & recording history (30 days / 1 GB)"), isOn: $preferences.historyEnabled)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("启用剪贴板历史（默认保留 7 天 / 200 条）", "Enable clipboard history (7 days / 200 items)"), isOn: Binding(
                    get: { preferences.clipboardHistoryEnabled },
                    set: { enabled in
                        preferences.clipboardHistoryEnabled = enabled
                        onClipboardToggle()
                    }
                ))
                .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("自动跳过密码管理器敏感 / 临时剪贴板标记", "Skip sensitive & transient password-manager items"), isOn: Binding(
                    get: { preferences.skipSensitiveClipboard },
                    set: { enabled in
                        preferences.skipSensitiveClipboard = enabled
                        onClipboardToggle()
                    }
                ))
                .font(AirType.rowTitle)
                if !preferences.skipSensitiveClipboard {
                    Text(L10n.t("已关闭敏感过滤：密码管理器或一次性验证码可能会被记录到本地剪贴板历史，请按需使用。", "Sensitive filter is off: passwords or one-time codes may be stored in local clipboard history."))
                        .font(AirType.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                }
            }

            AirInspectorSection(title: L10n.t("系统权限管理", "System Permissions"), icon: "checkmark.shield") {
                settingsRow(L10n.t("屏幕录制与系统录音", "Screen & System Audio Recording")) {
                    Button(L10n.t("打开系统设置…", "Open Settings…"), action: openPermissions)
                        .controlSize(.small)
                }
                Divider()
                settingsRow(L10n.t("辅助功能（剪贴板双击直粘光标处）", "Accessibility (paste directly at cursor)")) {
                    Button(L10n.t("打开系统设置…", "Open Settings…")) {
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

    private func relaunchApp() {
        let url = Bundle.main.bundleURL
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择快速保存文件夹", "Choose Quick Save Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = preferences.quickSaveDirectoryURL
        if AirTheme.runModalDialog(panel) == .OK, let url = panel.url {
            preferences.quickSaveDirectoryPath = url.path
        }
    }
}
