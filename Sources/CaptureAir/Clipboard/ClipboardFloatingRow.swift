import CaptureAirCore
import SwiftUI

struct ClipboardFloatingRow: View {
    let model: ClipboardFloatingModel
    let entry: ClipboardEntry

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let isSelected = model.selectedID == entry.id
        HStack(spacing: 9) {
            if entry.kind == .image, let thumb = model.loadThumbnail(for: entry) {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 48, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
            } else {
                Image(systemName: entry.kind == .image ? "photo" : "text.alignleft")
                    .font(.system(size: 13))
                    .foregroundStyle(entry.isPinned ? AirTheme.glacialBlue : .secondary)
                    .frame(width: 30, height: 30)
                    .background(
                        (entry.isPinned ? AirTheme.glacialBlue.opacity(0.14) : Color.primary.opacity(0.06)),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    if entry.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(AirTheme.glacialBlue)
                    }
                    if entry.kind == .text {
                        Text(entry.textContent ?? "")
                            .font(AirType.body)
                            .lineSpacing(2)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    } else {
                        Text(L10n.t("图片 · \(ByteCountFormatter.string(fromByteCount: entry.byteSize, countStyle: .file))", "Image · \(ByteCountFormatter.string(fromByteCount: entry.byteSize, countStyle: .file))"))
                            .font(AirType.rowTitle)
                            .foregroundStyle(.primary)
                    }
                }
                HStack(spacing: 8) {
                    Text(AirTheme.compactTimestamp(entry.createdAt))
                        .font(AirType.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if entry.kind == .text, let txt = entry.textContent {
                        Text(L10n.t("\(txt.count) 字", "\(txt.count) chars"))
                            .font(AirType.caption.monospacedDigit())
                            .foregroundStyle(.secondary.opacity(0.85))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(rowBackground(isSelected: isSelected))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.58 : 0.44) : Color.primary.opacity(hovered ? 0.14 : 0.06),
                    lineWidth: isSelected ? 1.2 : 0.75
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isIn in
            withAnimation(AirTheme.gentleEase) { hovered = isIn }
        }
        .onTapGesture(count: 2) {
            model.pasteEntry(entry)
        }
        .onTapGesture(count: 1) {
            model.copyEntry(entry)
        }
        .contextMenu {
            Button {
                model.pasteEntry(entry)
            } label: {
                Label(L10n.t("粘贴到光标处（双击）", "Paste at Cursor (Double-Click)"), systemImage: "doc.on.clipboard")
            }
            Button {
                model.copyEntry(entry)
            } label: {
                Label(L10n.t("复制", "Copy"), systemImage: "doc.on.doc")
            }

            Divider()

            if entry.kind == .text, let text = entry.textContent {
                Button {
                    model.editingEntry = entry
                } label: {
                    Label(L10n.t("编辑文本…", "Edit Text…"), systemImage: "pencil")
                }
                Button {
                    model.copyCollapsedLine(text)
                } label: {
                    Label(L10n.t("合并断行成一行并复制", "Join Lines & Copy"), systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                if ClipboardTextTransform.prettyPrintedJSON(text) != nil {
                    Button {
                        model.copyPrettyJSON(text)
                    } label: {
                        Label(L10n.t("格式化 JSON 并复制", "Format JSON & Copy"), systemImage: "curlybraces")
                    }
                }
                if let url = ClipboardTextTransform.detectedWebURL(text) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label(L10n.t("在浏览器打开链接", "Open Link in Browser"), systemImage: "safari")
                    }
                }
                Button {
                    model.stashEntry(entry)
                } label: {
                    Label(L10n.t("收藏到晾衣架", "Save to Stash"), systemImage: "tray.and.arrow.down")
                }
            } else if entry.kind == .image {
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onPinImage?(img, 2.0)
                    }
                } label: {
                    Label(L10n.t("置顶为贴图", "Pin to Screen"), systemImage: "pin")
                }
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onOpenEditor?(img, 2.0, L10n.t("剪贴板", "Clipboard"))
                    }
                } label: {
                    Label(L10n.t("在图片编辑器中打开", "Open in Editor"), systemImage: "slider.horizontal.3")
                }
                Button {
                    if let img = model.loadCGImage(for: entry) {
                        model.onRecognizeImage?(img)
                    }
                } label: {
                    Label(L10n.t("识别文字 / 二维码", "OCR / QR Code"), systemImage: "text.viewfinder")
                }
            }

            Divider()

            Button {
                model.togglePinEntry(entry)
            } label: {
                Label(entry.isPinned ? L10n.t("取消置顶", "Unpin") : L10n.t("置顶常用条目（永不过期）", "Pin Item (Never Expires)"), systemImage: entry.isPinned ? "pin.slash" : "pin.fill")
            }

            Button(role: .destructive) {
                model.deleteEntry(entry)
            } label: {
                Label(L10n.t("删除", "Delete"), systemImage: "trash")
            }
        }
    }

    private func rowBackground(isSelected: Bool) -> Color {
        if isSelected {
            return AirTheme.glacialBlue.opacity(scheme == .dark ? 0.20 : 0.11)
        }
        if hovered {
            return Color.primary.opacity(scheme == .dark ? 0.09 : 0.05)
        }
        return Color.primary.opacity(scheme == .dark ? 0.04 : 0.025)
    }
}

struct ClipboardTextEditSheet: View {
    @State var text: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(initialText: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _text = State(initialValue: initialText)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("编辑剪贴板文本", "Edit Clipboard Text")).font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
            HStack {
                Text(L10n.t("\(text.count) 字符", "\(text.count) chars"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.t("取消", "Cancel"), action: onCancel)
                Button(L10n.t("保存修改", "Save")) { onSave(text) }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 400, height: 260)
        .airWorkspace()
    }
}
