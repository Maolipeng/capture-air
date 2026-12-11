import AppKit
import CaptureAirCore
import SwiftUI

struct NewNoteSheet: View {
    @State private var title = ""
    @State private var text = ""
    let onSave: (String, String) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("新建晾衣架便签", "New Stash Note")).font(.headline)
            TextField(L10n.t("标题", "Title"), text: $title)
            TextEditor(text: $text)
                .frame(height: 120)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)))
            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel"), action: onCancel)
                Button(L10n.t("保存", "Save")) { onSave(title, text) }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 400)
        .airWorkspace()
    }
}

struct ImageCollageSheet: View {
    @Bindable var vm: LibraryViewModel
    @State private var options = CollageOptions()
    @State private var labels: [String] = [
        L10n.t("图 1", "Image 1"),
        L10n.t("图 2", "Image 2"),
        L10n.t("图 3", "Image 3"),
        L10n.t("图 4", "Image 4")
    ]
    @State private var previewImage: CGImage?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L10n.t("多图对比拼图", "Image Collage")).font(.title3.weight(.semibold))
                Spacer()
                Picker(L10n.t("布局", "Layout"), selection: $options.layout) {
                    ForEach(CollageLayout.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)

                Picker(L10n.t("底色", "Background"), selection: $options.background) {
                    ForEach(BackgroundPreset.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 130)
            }

            HStack(spacing: 14) {
                HStack {
                    Text(L10n.t("间距 \(Int(options.spacing))", "Spacing \(Int(options.spacing))")).font(.caption)
                    Slider(value: $options.spacing, in: 0...64)
                }
                HStack {
                    Text(L10n.t("圆角 \(Int(options.cornerRadius))", "Radius \(Int(options.cornerRadius))")).font(.caption)
                    Slider(value: $options.cornerRadius, in: 0...28)
                }
            }

            let chosen = vm.selectedAssetsForCollage()
            HStack(spacing: 8) {
                ForEach(Array(chosen.enumerated()), id: \.element.id) { idx, _ in
                    TextField(L10n.t("图 \(idx + 1) 标签（可留空）", "Label \(idx + 1) (optional)"), text: Binding(
                        get: { idx < labels.count ? labels[idx] : "" },
                        set: { if idx < labels.count { labels[idx] = $0 } }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
            }

            if let previewImage {
                Image(decorative: previewImage, scale: 2)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 340)
                    .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Button(L10n.t("取消", "Cancel")) { vm.showCollageSheet = false }
                Spacer()
                Button(L10n.t("在编辑器打开", "Open in Editor")) {
                    if let img = previewImage {
                        vm.showCollageSheet = false
                        vm.onOpenEditor?(img, 2.0, L10n.t("多图拼图", "Collage"))
                    }
                }
                .disabled(previewImage == nil)
                Button(L10n.t("复制并入库", "Copy & Save")) {
                    if let img = previewImage {
                        vm.onSaveCollage?(img)
                        vm.onCopyImage?(img)
                        vm.showCollageSheet = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(previewImage == nil)
            }
        }
        .padding(16)
        .frame(width: 740, height: 540)
        .airWorkspace()
        .onAppear { regenerate() }
        .onChange(of: options) { _, _ in regenerate() }
        .onChange(of: labels) { _, _ in regenerate() }
    }

    private func regenerate() {
        let chosen = vm.selectedAssetsForCollage()
        let items: [CollageItem] = chosen.enumerated().compactMap { idx, asset in
            guard let img = vm.loadImage(for: asset) else { return nil }
            let label = idx < labels.count ? labels[idx] : ""
            return CollageItem(image: img, label: label)
        }
        previewImage = try? ImageCollage.render(items: items, options: options)
    }
}
