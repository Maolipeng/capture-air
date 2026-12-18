import CaptureAirCore
import SwiftUI

enum SettingsSearchTarget: Hashable {
    case appearance, material, language, launchAtLogin, quickOverlay, closeEditor, colorPicker
    case screenshot, modeBar, recording, recordingAudio, microphone
    case globalShortcuts, editorShortcuts
    case exportScale, autoSave, naming
    case history, clipboard, privacy, permissions
}

struct SettingsSearchEntry: Identifiable {
    let id: SettingsSearchTarget
    let section: SettingsSection
    let title: String
    let keywords: String

    init(_ id: SettingsSearchTarget, _ section: SettingsSection, _ chinese: String, _ english: String, _ keywords: String) {
        self.id = id
        self.section = section
        self.title = L10n.t(chinese, english)
        self.keywords = "\(chinese) \(english) \(keywords)"
    }

    static let entries: [Self] = [
        .init(.appearance, .general, "应用外观", "Appearance", "主题 浅色 深色 跟随系统 dark light theme"),
        .init(.material, .general, "界面材质", "Surface Material", "玻璃 磨砂 透明 liquid glass classic frosted"),
        .init(.language, .general, "界面语言", "Language", "简体中文 英语 English Chinese localization"),
        .init(.launchAtLogin, .general, "登录时启动", "Launch at Login", "开机 自动启动 startup boot"),
        .init(.quickOverlay, .general, "角落快捷拖拽浮窗", "Corner Quick-Drag Overlay", "浮窗 停留时间 预览 拖拽 overlay thumbnail duration"),
        .init(.closeEditor, .general, "复制或保存后关闭编辑器", "Close Editor After Copy or Save", "退出 自动关闭 auto close"),
        .init(.colorPicker, .general, "屏幕取色偏好", "Color Picker", "颜色 色值 HEX RGB eyedropper"),
        .init(.screenshot, .capture, "截图行为", "Screenshot Behavior", "指针 快门声 十字线 阴影 窗口 延时 倒计时 cursor shutter crosshair delayed"),
        .init(.modeBar, .capture, "截图模式切换条与多屏", "Mode Bar & Multi-Display", "停靠 位置 分屏 工具栏 排序 顺序 长图 GIF OCR dock toolbar order position display monitor"),
        .init(.recording, .capture, "屏幕录制默认项", "Recording Defaults", "摄像头 画中画 鼠标轨迹 波纹 桌面图标 webcam ripple mouse"),
        .init(.recordingAudio, .capture, "默认录制系统声音", "Record System Audio by Default", "录屏声音 音轨 录音 system sound"),
        .init(.microphone, .capture, "默认录制麦克风旁白", "Record Microphone by Default", "麦克风设备 语音 输入 mic narration device"),
        .init(.globalShortcuts, .shortcuts, "全局截图快捷键", "Global Capture Shortcuts", "热键 呼出 剪贴板 hotkey keyboard global"),
        .init(.editorShortcuts, .shortcuts, "画布与编辑器快捷键", "Canvas & Editor Shortcuts", "撤销 重做 缩放 裁剪 复制 组合 多选 标注 样式 undo redo zoom group select style"),
        .init(.exportScale, .export, "导出格式与分辨率", "Export Format & Resolution", "Retina 1x 2x 像素 缩放 PNG JPEG PDF size"),
        .init(.autoSave, .export, "复制时同时快速保存", "Auto-Save When Copying", "自动保存 自动存图 快速保存 quick save auto save autosave"),
        .init(.naming, .export, "快速保存位置与命名", "Quick Save Folder & Naming", "路径 目录 文件名 模板 保存到哪里 filename folder template"),
        .init(.history, .library, "记录截图与录屏历史", "Keep Capture History", "截图历史 留存 存储 history retention"),
        .init(.clipboard, .library, "启用剪贴板历史", "Enable Clipboard History", "复制记录 粘贴板 clipboard history"),
        .init(.privacy, .library, "跳过剪贴板敏感内容", "Skip Sensitive Clipboard Items", "隐私 密钥 密码 passwords credentials privacy"),
        .init(.permissions, .library, "系统权限管理", "System Permissions", "屏幕录制 系统录音 辅助功能 access accessibility authorization"),
    ]

    static func matching(_ query: String) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return [] }
        func matches(_ text: String) -> Bool {
            terms.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
        }
        let available = entries.filter { entry in
            if AppEdition.isLite && (entry.section == .library || entry.id == .colorPicker) {
                return false
            }
            if #available(macOS 15, *) { return true }
            return entry.id != .microphone
        }
        let direct = available.filter { matches($0.keywords) }
        let section = available.filter { entry in
            !direct.contains { $0.id == entry.id } && matches("\(entry.keywords) \(entry.section.title)")
        }
        return direct + section
    }
}

extension EnvironmentValues {
    @Entry var highlightedSettingsTarget: SettingsSearchTarget? = nil
}

struct SettingsTargetReadyKey: PreferenceKey {
    static let defaultValue: SettingsSearchTarget? = nil

    static func reduce(value: inout SettingsSearchTarget?, nextValue: () -> SettingsSearchTarget?) {
        value = nextValue() ?? value
    }
}

extension View {
    func settingsSearchTarget(_ target: SettingsSearchTarget) -> some View {
        modifier(SettingsSearchAnchor(target: target))
    }
}

private struct SettingsSearchAnchor: ViewModifier {
    let target: SettingsSearchTarget
    @Environment(\.highlightedSettingsTarget) private var highlighted
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let active = highlighted == target
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        content
            .background { shape.fill(AirTheme.glacialBlue.opacity(active ? 0.12 : 0)).padding(-4) }
            .overlay {
                shape.strokeBorder(AirTheme.glacialBlue.opacity(active ? 0.68 : 0), lineWidth: 1)
                    .padding(-4)
                    .allowsHitTesting(false)
            }
            .background {
                if active {
                    GeometryReader { geometry in
                        Color.clear.preference(key: SettingsTargetReadyKey.self, value: geometry.size.height > 0 ? target : nil)
                    }
                }
            }
            .animation(reduceMotion ? nil : AirTheme.gentleEase, value: active)
            .id(target)
    }
}
