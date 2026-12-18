import AppKit
import CaptureAirCore
import SwiftUI

struct ShortcutSettingsView: View {
    let shortcuts: Shortcuts

    var body: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("全局截图快捷键", "Global Shortcuts"), icon: "command") {
                HStack {
                    Text(L10n.t("修饰键组合", "Modifier Keys")).font(AirType.rowTitle)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { shortcuts.modifier },
                        set: { shortcuts.changeModifier($0) }
                    )) {
                        ForEach(ShortcutModifier.allCases) { Text($0.symbol).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                }
                Divider()
                ForEach(Array(ShortcutAction.availableCases.enumerated()), id: \.element) { idx, action in
                    if idx > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(action.title).font(AirType.rowTitle)
                            Spacer()
                            AirKeycap(text: shortcuts.modifier.symbol)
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
            .settingsSearchTarget(.globalShortcuts)

            AirInspectorSection(title: L10n.t("常用画布与编辑器快捷键", "Canvas & Editor Shortcuts"), icon: "keyboard") {
                shortcutHintRow(L10n.t("确认复制并完成截图", "Copy and finish capture"), keys: "Return  /  ⌘C")
                Divider()
                shortcutHintRow(L10n.t("区域 / 窗口快速切换", "Toggle Area / Window mode"), keys: "Space")
                Divider()
                shortcutHintRow(L10n.t("拖选时整体移动选区", "Move the whole area while dragging"), keys: L10n.t("按住 Space", "Hold Space"))
                Divider()
                shortcutHintRow(L10n.t("拖选时以起点为中心缩放", "Resize from center while dragging"), keys: L10n.t("按住 ⌥", "Hold ⌥"))
                Divider()
                shortcutHintRow(L10n.t("编辑中移动选区 / 在选区外重新框选", "Move area / click outside to reselect"), keys: L10n.t("⌘ + 拖动 / 点击外部", "⌘ + Drag / Click outside"))
                Divider()
                shortcutHintRow(L10n.t("点选快捷浮窗主卡片后：复制 / 保存 / 编辑 / 关闭", "After clicking the main overlay thumbnail: Copy / Save / Edit / Close"), keys: L10n.t("⌘C  /  ⌘S  /  ⌘E  /  ⌘W 或 Esc", "⌘C  /  ⌘S  /  ⌘E  /  ⌘W or Esc"))
                Divider()
                shortcutHintRow(L10n.t("微调选区或标注位置（+Shift 10px）", "Nudge area or layer (+Shift for 10px)"), keys: "← ↑ → ↓")
                Divider()
                shortcutHintRow(L10n.t("逐像素调整选区大小（+Shift 10px）", "Resize selection 1px (+Shift for 10px)"), keys: L10n.t("⌥ + 方向键", "⌥ + Arrows"))
                Divider()
                shortcutHintRow(L10n.t("按住拖动任意标注（不切工具）", "Drag any layer without switching tools"), keys: L10n.t("⌥ + 拖动", "⌥ + Drag"))
                Divider()
                shortcutHintRow(L10n.t("移动工具下多选标注", "Select multiple annotations with Move"), keys: L10n.t("⇧ + 点选", "⇧ + Click"))
                Divider()
                shortcutHintRow(L10n.t("组合 / 取消组合", "Group / Ungroup annotations"), keys: "⌘G  /  ⇧⌘G")
                Divider()
                shortcutHintRow(L10n.t("复制 / 粘贴标注样式", "Copy / Paste annotation style"), keys: "⌥⌘C  /  ⌥⌘V")
                Divider()
                shortcutHintRow(L10n.t("原地修改已有文字 / 批注标签", "Edit text or callout in place"), keys: L10n.t("双击文字", "Double-Click"))
                Divider()
                shortcutHintRow(L10n.t("快速保存 / 另存为 / 打开编辑器", "Quick Save / Save As / Open Editor"), keys: "⌘S  /  ⇧⌘S  /  ⌘E")
                Divider()
                shortcutHintRow(L10n.t("撤销 / 重做 / 删除标注或重划选区", "Undo / Redo / Delete layer or reselect"), keys: "⌘Z  /  ⇧⌘Z  /  Delete")
                Divider()
                shortcutHintRow(L10n.t("录屏中添加步骤标记", "Add step marker while recording"), keys: "⌥⇧M")
            }
            .settingsSearchTarget(.editorShortcuts)
        }
    }

    private func shortcutHintRow(_ label: String, keys: String) -> some View {
        HStack {
            Text(label).font(AirType.rowTitle).foregroundStyle(.secondary)
            Spacer()
            AirKeycap(text: keys)
        }
    }
}
