import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryStashView: View {
    @Bindable var vm: LibraryViewModel

    var body: some View {
        Group {
            if vm.stashItems.isEmpty {
                ContentUnavailableView(
                    L10n.t("晾衣架还是空的", "Stash is Empty"),
                    systemImage: "tray.full",
                    description: Text(L10n.t("可将 Finder 文件直接拖入此处，或从截图历史/角落浮窗一键收纳素材与便签。", "Drop Finder files here, or stash captures and notes from History or the Quick Overlay."))
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 14)], spacing: 14) {
                        ForEach(vm.stashItems) { item in
                            stashCard(item)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in vm.addFileBookmarks([url]) }
                }
            }
            return true
        }
    }

    private func stashCard(_ item: StashEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: item.kind == .note ? "note.text" : item.kind == .fileBookmark ? "doc.fill" : "photo")
                    .foregroundStyle(.secondary)
                Text(item.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button(role: .destructive) {
                    try? vm.store.removeStashEntry(id: item.id)
                    vm.reloadAll()
                } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .help(L10n.t("从晾衣架移除", "Remove from Stash"))
            }

            switch item.kind {
            case .assetRef:
                if let assetID = item.assetID,
                   let asset = try? vm.store.fetchAsset(id: assetID) {
                    LibraryThumbnail(id: asset.id) {
                        await vm.loadThumbnail(for: asset)
                    }
                        .frame(height: 118)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    HStack {
                        if asset.kind == .recording {
                            Button(L10n.t("播放", "Play")) {
                                NSWorkspace.shared.open(vm.store.assetURL(for: asset))
                            }
                            .controlSize(.small)
                            Button(L10n.t("复制视频", "Copy Video")) {
                                let url = vm.store.assetURL(for: asset)
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.writeObjects([url as NSURL])
                                pb.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
                                vm.statusMessage = L10n.t("已复制视频文件，可直接 ⌘V 发送", "Video copied — press ⌘V to paste")
                            }
                            .controlSize(.small)
                            Button("Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([vm.store.assetURL(for: asset)])
                            }
                            .controlSize(.small)
                        } else {
                            Button(L10n.t("编辑", "Edit")) {
                                vm.openAssetInEditor(asset)
                            }
                            .controlSize(.small)
                            Button(L10n.t("复制", "Copy")) {
                                if let img = vm.loadImage(for: asset) {
                                    vm.onCopyImage?(img)
                                    vm.statusMessage = L10n.t("已复制收纳图片", "Copied stashed image")
                                }
                            }
                            .controlSize(.small)
                            Button(L10n.t("置顶", "Pin")) {
                                if let img = vm.loadImage(for: asset) {
                                    vm.onPinImage?(img, 2.0)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                } else {
                    Text(L10n.t("关联图片不可用", "Linked image unavailable")).font(.caption).foregroundStyle(.secondary)
                }

            case .note:
                Text(item.noteText ?? "")
                    .font(.callout)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(L10n.t("复制便签", "Copy Note")) {
                    vm.onCopyText?(item.noteText ?? "")
                    vm.statusMessage = L10n.t("已复制便签内容", "Copied note text")
                }
                .controlSize(.small)

            case .fileBookmark:
                if let resolved = vm.store.resolveStashFileURL(item) {
                    Text(resolved.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    HStack {
                        Button(L10n.t("打开", "Open")) { NSWorkspace.shared.open(resolved) }
                            .controlSize(.small)
                        Button(L10n.t("在 Finder 显示", "Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([resolved])
                        }
                        .controlSize(.small)
                        Button(L10n.t("复制路径", "Copy Path")) {
                            vm.onCopyText?(resolved.path)
                            vm.statusMessage = L10n.t("已复制文件路径", "Copied file path")
                        }
                        .controlSize(.small)
                    }
                } else {
                    Label(L10n.t("原文件已移动或删除", "Original file moved or deleted"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button(L10n.t("重新定位文件…", "Relocate File…")) {
                        vm.relocateFile(item)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.primary.opacity(0.12)))
    }
}
