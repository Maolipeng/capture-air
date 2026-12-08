import CaptureAirCore
import SwiftUI

struct ClipboardFloatingView: View {
    @Bindable var model: ClipboardFloatingModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        AirFloatingChrome(cornerRadius: 16, padding: 12) {
            VStack(spacing: 9) {
                headerRow
                searchAndFilterRow

                if !model.preferences.clipboardHistoryEnabled {
                    enablePromptBanner
                }

                if model.filteredEntries.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(model.filteredEntries) { entry in
                                ClipboardFloatingRow(model: model, entry: entry)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                footerRow
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $model.editingEntry) { entry in
            ClipboardTextEditSheet(initialText: entry.textContent ?? "") { updated in
                model.saveEditedText(for: entry, newText: updated)
            } onCancel: {
                model.editingEntry = nil
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 7) {
            // Draggable title bar area (AppKit performDrag works reliably on borderless nonactivating panels)
            HStack(spacing: 7) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.65))
                let dotColor: Color = !model.preferences.clipboardHistoryEnabled
                    ? .secondary
                    : model.monitor.isTemporarilyPaused ? AirTheme.adaptiveAmber : .green
                AirLiveDot(color: dotColor, pulsing: false)
                Text(L10n.t("剪贴板", "Clipboard"))
                    .font(AirType.panelTitle)
                if model.monitor.isTemporarilyPaused {
                    Text(L10n.t("已暂停记录", "Paused"))
                        .font(AirType.badge)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(AirTheme.adaptiveAmber.opacity(0.16), in: Capsule())
                }
                Spacer(minLength: 4)
            }
            .frame(height: 26)
            .contentShape(Rectangle())
            .overlay(AirWindowDragArea(onDoubleClick: { model.onToggleMinimize?() }))
            .help(L10n.t("按住拖动移动悬浮窗 · 双击收起成图标", "Drag to move panel · Double-click to minimize to orb"))

            if model.preferences.clipboardHistoryEnabled {
                AirIconButton(
                    icon: model.monitor.isTemporarilyPaused ? "play.circle.fill" : "pause.circle",
                    title: model.monitor.isTemporarilyPaused ? L10n.t("恢复自动记录", "Resume Recording") : L10n.t("临时暂停记录（保护敏感内容）", "Pause Recording (Privacy)"),
                    isSelected: model.monitor.isTemporarilyPaused,
                    size: CGSize(width: 26, height: 26),
                    tint: AirTheme.adaptiveAmber
                ) {
                    model.monitor.toggleTemporaryPause()
                    model.flashStatus(model.monitor.isTemporarilyPaused ? L10n.t("已临时暂停记录", "Recording paused") : L10n.t("已恢复自动记录", "Recording resumed"))
                }
            }

            AirIconButton(
                icon: model.isWindowPinned ? "pin.fill" : "pin",
                title: model.isWindowPinned ? L10n.t("取消悬浮窗置顶", "Unpin Panel") : L10n.t("钉住悬浮窗（不自动收起）", "Pin Panel Open"),
                isSelected: model.isWindowPinned,
                size: CGSize(width: 26, height: 26)
            ) {
                model.isWindowPinned.toggle()
                model.flashStatus(model.isWindowPinned ? L10n.t("悬浮窗已钉住置顶", "Panel pinned open") : L10n.t("已取消钉住", "Panel unpinned"))
            }

            AirIconButton(
                icon: "minus",
                title: L10n.t("收起为悬浮图标（不遮挡屏幕）", "Minimize to Floating Orb"),
                size: CGSize(width: 26, height: 26)
            ) {
                model.onToggleMinimize?()
            }

            AirIconButton(icon: "xmark", title: L10n.t("关闭 (Esc)", "Close (Esc)"), size: CGSize(width: 26, height: 26)) {
                model.onClose?()
            }
        }
    }

    private var searchAndFilterRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("搜索复制过的文字…", "Search clipboard…"), text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onChange(of: model.searchText) { _, _ in model.reload() }
                if !model.searchText.isEmpty {
                    Button {
                        model.searchText = ""
                        model.reload()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 29)
            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.6))

            AirSegmentedControl(
                options: ClipboardFilterKind.allCases,
                selection: model.filter,
                title: \.title,
                height: 24
            ) { kind in
                model.filter = kind
            }
        }
    }

    private var enablePromptBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(AirTheme.glacialBlue)
            Text(L10n.t("剪贴板自动记录尚未开启", "Clipboard history is off"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.t("立即开启", "Enable")) {
                model.preferences.clipboardHistoryEnabled = true
                model.monitor.setEnabled(true)
                model.flashStatus(L10n.t("已开启剪贴板历史", "Clipboard history enabled"))
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .tint(AirTheme.glacialBlue)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AirTheme.glacialBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 28))
                .foregroundStyle(.secondary.opacity(0.65))
            Text(model.searchText.isEmpty ? L10n.t("暂无剪贴板记录", "No Clipboard History") : L10n.t("未找到匹配内容", "No Matches"))
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text(L10n.t("复制文字或图片后会自动出现在这里", "Copied text and images appear here automatically"))
                .font(.caption)
                .foregroundStyle(.secondary.opacity(0.8))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerRow: some View {
        VStack(spacing: 5) {
            if model.needsAccessibilityPrompt {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AirTheme.adaptiveAmber)
                    Text(L10n.t("开启辅助功能权限后，双击可直接粘贴到光标处", "Grant Accessibility access to paste on double-click"))
                        .font(AirType.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .lineLimit(1)
                    Spacer()
                    Button(L10n.t("去开启", "Open Settings")) {
                        model.requestAccessibilityPermission()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(AirTheme.adaptiveAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Text(model.statusMessage ?? L10n.t("单击复制 · 双击直粘 · 右键更多操作", "Click to copy · Double-click to paste · Right-click for more"))
                    .font(AirType.caption)
                    .foregroundStyle(model.statusMessage != nil ? AirTheme.glacialBlue : .secondary)
                    .lineLimit(1)
                Spacer()
                Text(L10n.t("\(model.filteredEntries.count) 条", "\(model.filteredEntries.count) \(model.filteredEntries.count == 1 ? "item" : "items")"))
                    .font(AirType.captionMedium.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 18)
            .contentShape(Rectangle())
            .overlay(AirWindowDragArea())
        }
    }
}
