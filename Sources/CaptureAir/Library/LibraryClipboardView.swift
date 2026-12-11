import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryClipboardView: View {
    @Bindable var vm: LibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Toggle(L10n.t("启用剪贴板历史", "Enable Clipboard History"), isOn: Binding(
                    get: { vm.preferences.clipboardHistoryEnabled },
                    set: { enabled in
                        vm.preferences.clipboardHistoryEnabled = enabled
                        vm.clipboardMonitor.setEnabled(enabled)
                    }
                ))
                Toggle(L10n.t("跳过密码管理器敏感标记", "Skip Password Manager Items"), isOn: Binding(
                    get: { vm.preferences.skipSensitiveClipboard },
                    set: { enabled in
                        vm.preferences.skipSensitiveClipboard = enabled
                        vm.clipboardMonitor.skipSensitiveTypes = enabled
                    }
                ))
                Spacer()
                if vm.clipboardMonitor.pausedBySystemPolicy {
                    Label(L10n.t("系统已拒绝自动读取，可改用手动导入", "Auto-read blocked by system; use Import Clipboard"), systemImage: "hand.raised.fill")
                        .font(.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.25))

            if vm.clipboardItems.isEmpty {
                ContentUnavailableView(
                    L10n.t("暂无剪贴板条目", "No Clipboard Items"),
                    systemImage: "doc.on.clipboard",
                    description: Text(L10n.t("开启后仅本地保存纯文本与图片，默认保留 7 天 / 200 条 / 128 MB。", "Stores plain text and images locally only (default: 7 days / 200 items / 128 MB)."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(vm.clipboardItems) { entry in
                    HStack(spacing: 12) {
                        if entry.kind == .image {
                            LibraryThumbnail(id: entry.id, contentMode: .fit, placeholder: "photo") {
                                await vm.loadClipboardThumbnail(for: entry)
                            }
                                .frame(width: 64, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        } else {
                            Image(systemName: "text.alignleft")
                                .frame(width: 40, height: 40)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                if entry.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(AirTheme.glacialBlue)
                                }
                                if entry.kind == .text {
                                    Text(entry.textContent ?? "")
                                        .lineLimit(2)
                                        .font(.callout)
                                } else {
                                    Text(L10n.t("剪贴板图片（\(vm.formatBytes(entry.byteSize))）", "Clipboard Image (\(vm.formatBytes(entry.byteSize)))"))
                                        .font(.callout.weight(.medium))
                                }
                            }
                            Text(AirTheme.compactTimestamp(entry.createdAt))
                                .font(AirType.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            try? vm.store.setClipboardPinned(id: entry.id, pinned: !entry.isPinned)
                            vm.reloadAll()
                        } label: {
                            Image(systemName: entry.isPinned ? "pin.fill" : "pin")
                        }
                        .controlSize(.small)
                        .help(entry.isPinned ? L10n.t("取消置顶", "Unpin") : L10n.t("置顶常用条目", "Pin Item"))

                        Button(L10n.t("复制回剪贴板", "Copy")) {
                            if entry.kind == .text, let txt = entry.textContent {
                                vm.onCopyText?(txt)
                                vm.statusMessage = L10n.t("已复制文本回剪贴板", "Copied text to clipboard")
                            } else if let img = vm.loadClipboardImage(for: entry) {
                                vm.onCopyImage?(img)
                                vm.statusMessage = L10n.t("已复制图片回剪贴板", "Copied image to clipboard")
                            }
                        }
                        .controlSize(.small)

                        if entry.kind == .image {
                            Button(L10n.t("编辑", "Edit")) {
                                if let img = vm.loadClipboardImage(for: entry) {
                                    vm.onOpenEditor?(img, 2.0, L10n.t("剪贴板", "Clipboard"))
                                }
                            }
                            .controlSize(.small)
                        }

                        Button(role: .destructive) {
                            try? vm.store.deleteClipboardEntry(id: entry.id)
                            vm.reloadAll()
                        } label: { Image(systemName: "trash") }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}
