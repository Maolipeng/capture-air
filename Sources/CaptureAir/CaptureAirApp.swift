import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class CaptureAirDelegate: NSObject, NSApplicationDelegate {
    let controller = CaptureController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.preferences.applyAppearance()
        installStandardEditMenu()
        controller.shortcuts.start { [weak controller] in controller?.handleShortcut($0) }
    }

    func applicationWillTerminate(_ notification: Notification) {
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
            Button("全屏截图") { controller.start(.fullScreen) }
            Button("重用上次选区") { controller.startReuseLastSelection() }
                .disabled(!controller.canReuseLastSelection())

            Menu("延时截图") {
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
            Button("全屏录屏 (MP4)…") { controller.start(.recordFullScreen) }
            Divider()
            Button("录制 GIF 动图…") { controller.start(.recordGIF) }
        }
        .disabled(controller.isCapturing || controller.isRecording)

        Divider()

        Group {
            Button("屏幕取色") { controller.start(.colorPicker) }
            Button("像素测量") { controller.start(.measure) }
        }
        .disabled(controller.isCapturing || controller.isRecording)

        Menu("演示与镜像") {
            Button(controller.isWhiteboardActive ? "退出演示画板" : "开启屏幕画板    \(controller.shortcuts.hint(for: .whiteboard))") {
                controller.toggleWhiteboard()
            }
            Divider()
            Button("实时区域镜像…") { controller.start(.mirrorRegion) }
                .disabled(controller.isCapturing || controller.isRecording || controller.isMirrorActive)
            Button("实时窗口镜像…") { controller.start(.mirrorWindow) }
                .disabled(controller.isCapturing || controller.isRecording || controller.isMirrorActive)
        }

        Divider()

        Button("AI 助手面板…") { controller.openAIPanel() }
        Button("超级动作编排…") { controller.openSuperActions() }

        Divider()

        Button("打开图片编辑…") { controller.openImageFile() }
        Button("快捷翻译…") { controller.openQuickTranslate() }

        Divider()

        Button("剪贴板悬浮窗    \(controller.shortcuts.hint(for: .clipboardPanel))") {
            controller.toggleClipboardFloatingPanel()
        }
        Button("剪贴板图片一键贴图    \(controller.shortcuts.hint(for: .pinClipboard))") {
            controller.pinImageFromClipboard()
        }

        Divider()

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

        Divider()

        Button("设置…") { controller.showSettings() }
            .keyboardShortcut(",", modifiers: .command)
        Button("屏幕录制权限…") { controller.openPermissionSettings() }

        Divider()

        Button("退出拾屏") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}

struct CaptureSettings: View {
    @Bindable var preferences: AppPreferences
    let shortcuts: Shortcuts
    let openPermissions: () -> Void
    let onClipboardToggle: () -> Void

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("通用", systemImage: "gearshape") }
            captureTab
                .tabItem { Label("捕捉与录屏", systemImage: "viewfinder") }
            shortcutsTab
                .tabItem { Label("快捷键", systemImage: "command") }
            exportTab
                .tabItem { Label("导出", systemImage: "square.and.arrow.up") }
            libraryTab
                .tabItem { Label("资料库与权限", systemImage: "tray.full") }
        }
        .frame(width: 580, height: 510)
    }

    private var generalTab: some View {
        Form {
            Section("外观与启动") {
                Picker("应用外观", selection: $preferences.appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                Toggle("登录 macOS 时自动启动拾屏", isOn: $preferences.launchAtLogin)
                if let err = preferences.loginItemError {
                    Text(err).font(.caption).foregroundStyle(AirTheme.adaptiveAmber)
                }
                Toggle("截图完成后显示角落快捷拖拽浮窗", isOn: $preferences.quickOverlayEnabled)
            }
            Section("取色偏好") {
                Picker("默认复制颜色格式", selection: $preferences.colorFormat) {
                    ForEach(ColorCopyFormat.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
    }

    private var captureTab: some View {
        Form {
            Section("截图模式切换条") {
                Toggle("截图时显示快捷模式切换条", isOn: $preferences.showCaptureModeDock)

                if preferences.showCaptureModeDock {
                    Picker("默认停靠位置", selection: $preferences.captureModeDockPosition) {
                        ForEach(CaptureModeDockPosition.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Toggle("记住手动拖动后的位置", isOn: $preferences.captureModeDockRememberDrag)
                        Spacer()
                        if preferences.hasCustomModeDockOrigin {
                            Button("恢复默认位置") {
                                preferences.resetCaptureModeDockCustomPosition()
                            }
                            .controlSize(.small)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("主菜单栏显示的模式（取消勾选后自动收纳进「更多 ▾」）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            ForEach(QuickCaptureTab.allCases) { tab in
                                Toggle(tab.title, isOn: Binding(
                                    get: { preferences.isDockTabVisible(tab) },
                                    set: { preferences.setDockTab(tab, visible: $0) }
                                ))
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                }
            }

            Section("屏幕录制默认项") {
                Toggle("默认录制系统声音", isOn: $preferences.recordSystemAudio)
                if #available(macOS 15.0, *) {
                    Toggle("默认录制麦克风旁白", isOn: $preferences.recordMicrophone)
                    if preferences.recordMicrophone {
                        let mics = AudioInputDevice.availableMicrophones()
                        Picker("默认麦克风设备", selection: $preferences.recordMicrophoneDeviceID) {
                            Text("跟随系统默认").tag("")
                            ForEach(mics) { mic in
                                Text(mic.name).tag(mic.id)
                            }
                        }
                    }
                }
                Toggle("默认显示鼠标移动轨迹", isOn: $preferences.recordShowMouseTrail)
                Toggle("默认显示鼠标点击波纹", isOn: $preferences.recordShowClickRipple)
            }
        }
        .formStyle(.grouped)
    }

    private var shortcutsTab: some View {
        Form {
            Section("全局截图快捷键") {
                ForEach(ShortcutAction.allCases, id: \.self) { action in
                    HStack {
                        Text(action.title)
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
                            .font(.caption)
                    }
                }
                if let feedback = shortcuts.feedback {
                    Label(feedback, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Section("常用画布快捷键") {
                shortcutHintRow("快速保存 / 另存为", keys: "⌘S  /  ⇧⌘S")
                shortcutHintRow("复制截图 / 打开编辑器", keys: "⌘C  /  ⌘E")
                shortcutHintRow("撤销 / 重做标注", keys: "⌘Z  /  ⇧⌘Z")
                shortcutHintRow("录屏中添加步骤标记", keys: "⌥⇧M")
            }
        }
        .formStyle(.grouped)
    }

    private func shortcutHintRow(_ label: String, keys: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            AirKeycap(text: keys)
        }
    }

    private var exportTab: some View {
        Form {
            Section("Retina 缩放") {
                Picker("复制默认缩放", selection: $preferences.copyScale) {
                    ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("保存默认缩放", selection: $preferences.saveScale) {
                    ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("复制截图时同时快速保存到预设目录", isOn: $preferences.copyAlsoSaves)
            }
            Section("快速保存位置与命名") {
                TextField("命名模板", text: $preferences.filenameTemplate)
                Text("可用占位符：{date} 日期、{time} 时间、{app} 来源应用名")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("保存目录") {
                    HStack(spacing: 8) {
                        Text(preferences.quickSaveDirectoryURL.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("更改目录…") { chooseSaveFolder() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var libraryTab: some View {
        Form {
            Section("本地历史与隐私") {
                Toggle("记录截图与录屏历史（默认保留 30 天 / 1 GB）", isOn: $preferences.historyEnabled)
                Toggle("启用剪贴板历史（默认保留 7 天 / 200 条）", isOn: Binding(
                    get: { preferences.clipboardHistoryEnabled },
                    set: { enabled in
                        preferences.clipboardHistoryEnabled = enabled
                        onClipboardToggle()
                    }
                ))
                Toggle("自动跳过密码管理器敏感 / 临时剪贴板标记", isOn: Binding(
                    get: { preferences.skipSensitiveClipboard },
                    set: { enabled in
                        preferences.skipSensitiveClipboard = enabled
                        onClipboardToggle()
                    }
                ))
                if !preferences.skipSensitiveClipboard {
                    Text("已关闭敏感过滤：密码管理器或一次性验证码可能会被记录到本地剪贴板历史，请按需使用。")
                        .font(.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                }
            }
            Section("系统权限") {
                LabeledContent("屏幕录制与系统录音") {
                    Button("打开系统设置…", action: openPermissions)
                }
                LabeledContent("辅助功能（剪贴板双击直粘光标处）") {
                    Button("打开系统设置…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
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
