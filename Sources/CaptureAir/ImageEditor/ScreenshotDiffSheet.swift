import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Screenshot Diff Sheet

private enum DiffViewMode: Int, CaseIterable, Identifiable {
    case highlight = 0
    case overlay = 1
    case curtain = 2
    case sideBySide = 3

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .highlight: L10n.t("差异高亮", "Highlight")
        case .overlay: L10n.t("叠加透明", "Overlay")
        case .curtain: L10n.t("卷帘对比", "Curtain")
        case .sideBySide: L10n.t("并排对比", "Side-by-Side")
        }
    }
}

struct ScreenshotDiffSheet: View {
    @Bindable var model: ImageEditorModel
    @State private var viewMode: DiffViewMode = .highlight
    @State private var overlayOpacity: Double = 0.5
    @State private var curtainRatio: CGFloat = 0.5
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 12) {
            headerBar

            if let err = model.diffErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AirTheme.adaptiveAmber)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(AirTheme.adaptiveAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let res = model.diffResult, let base = model.diffBaseline {
                metricsAndControlsBar(result: res, baseline: base)
                diffStage(result: res, baseline: base)
            } else {
                emptyBaselineDropzone
            }

            footerBar
        }
        .padding(16)
        .frame(width: 920, height: 660)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(AirTheme.glacialBlue, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                    .background(AirTheme.glacialBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        Label(L10n.t("松手导入基准图（支持 PNG / JPG / WebP / PSD）", "Drop to Import Baseline (PNG / JPG / WebP / PSD)"), systemImage: "doc.badge.plus")
                            .font(.headline)
                            .foregroundStyle(AirTheme.glacialBlue)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .airGlassSurface(in: Capsule(), variant: .regular, interactive: false, includeBehindWindowBacking: false, shadowRadius: 8, shadowY: 2)
                    )
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("截图差异对比", "Screenshot Diff")).font(.title3.weight(.semibold))
                if let base = model.diffBaseline {
                    Text(L10n.t(
                        "基准：\(base.sourceName ?? "已存基准图")（\(base.image.width) × \(base.image.height) px）",
                        "Baseline: \(base.sourceName ?? "Saved Baseline") (\(base.image.width) × \(base.image.height) px)"
                    ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()

            Button {
                model.importBaselineFromFile(openDiffAfter: true)
            } label: {
                Label(
                    model.diffBaseline == nil
                        ? L10n.t("导入基准图 (PNG / PSD)…", "Import Baseline (PNG / PSD)…")
                        : L10n.t("更换基准图…", "Replace Baseline…"),
                    systemImage: "folder.badge.plus"
                )
            }
            .controlSize(.small)

            Picker(L10n.t("视图", "View"), selection: $viewMode) {
                ForEach(DiffViewMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 340)
        }
    }

    private func metricsAndControlsBar(result res: DiffResult, baseline: DiffBaseline) -> some View {
        HStack(spacing: 12) {
            Label(
                L10n.t(
                    "差异像素：\(res.changedPixels) / \(res.totalPixels)（\(res.diffPercentString)）",
                    "Changed Pixels: \(res.changedPixels) / \(res.totalPixels) (\(res.diffPercentString))"
                ),
                systemImage: res.changedPixels == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
            )
            .font(.callout.monospacedDigit())
            .foregroundStyle(res.changedPixels == 0 ? .green : AirTheme.adaptiveAmber)

            if res.sizeMismatch {
                Toggle(isOn: Binding(
                    get: { model.diffAlignment == .scaleToBaseline },
                    set: { scale in
                        model.diffAlignment = scale ? .scaleToBaseline : .cropOverlap
                        model.recomputeDiff()
                    }
                )) {
                    Text(L10n.t("按基准图尺寸缩放对齐", "Scale to Baseline Size"))
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help(L10n.t("当设计稿（如 1x PSD）与 Retina 2x 截图尺寸不一致时，自动将当前图按基准图尺寸缩放后再比对", "Scale the current capture to match the baseline dimensions (e.g. 1x PSD vs 2x Retina)"))
            }

            Spacer()

            if viewMode == .highlight {
                HStack(spacing: 6) {
                    Text(L10n.t("容差 \(Int(model.diffTolerance))", "Tolerance \(Int(model.diffTolerance))"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Slider(value: $model.diffTolerance, in: 0...16, step: 1)
                        .controlSize(.small)
                        .frame(width: 96)
                        .onChange(of: model.diffTolerance) { _, _ in model.recomputeDiff() }
                }
            } else if viewMode == .overlay {
                HStack(spacing: 6) {
                    Text(L10n.t("当前图不透明度 \(Int(overlayOpacity * 100))%", "Current Opacity \(Int(overlayOpacity * 100))%"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Slider(value: $overlayOpacity, in: 0...1)
                        .controlSize(.small)
                        .frame(width: 110)
                    Button("50%") { overlayOpacity = 0.5 }
                        .controlSize(.mini)
                }
            } else if viewMode == .curtain {
                Text(L10n.t("左右拖动中线对比基准图与当前图", "Drag the divider left or right to compare"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func diffStage(result res: DiffResult, baseline: DiffBaseline) -> some View {
        switch viewMode {
        case .highlight:
            ZStack {
                Image(decorative: res.highlightedImage, scale: 2)
                    .resizable()
                    .scaledToFit()
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .overlay:
            ZStack {
                ZStack {
                    Image(decorative: res.alignedBaselineImage, scale: 2)
                        .resizable()
                        .scaledToFit()
                    Image(decorative: res.alignedCurrentImage, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .opacity(overlayOpacity)
                }
                .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .curtain:
            DiffCurtainCompareView(
                baselineImage: res.alignedBaselineImage,
                currentImage: res.alignedCurrentImage,
                ratio: $curtainRatio
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .sideBySide:
            HStack(spacing: 12) {
                VStack(spacing: 6) {
                    Text(L10n.t("基准图 · \(baseline.sourceName ?? "已存基准")", "Baseline · \(baseline.sourceName ?? "Saved Baseline")"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Image(decorative: res.alignedBaselineImage, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(spacing: 6) {
                    Text(L10n.t("当前图", "Current"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Image(decorative: res.alignedCurrentImage, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyBaselineDropzone: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.split.2x1")
                .font(.system(size: 36))
                .foregroundStyle(AirTheme.glacialBlue.opacity(0.85))
            Text(L10n.t("拖入或选择一张基准图开始对比", "Drop or Choose a Baseline Image to Compare"))
                .font(.headline)
            Text(L10n.t("支持直接导入设计师的 .psd（需开启最大化兼容性）、PNG、JPG、WebP 或 HEIC，也可在另一张截图中点「设为对比基准」。", "Supports .psd (with Maximize Compatibility), PNG, JPG, WebP, or HEIC. You can also set any capture as the baseline."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            AirPrimaryCTA(title: L10n.t("选择基准图文件（PNG / PSD）…", "Choose Baseline File (PNG / PSD)…"), icon: "folder.badge.plus", height: 32) {
                model.importBaselineFromFile(openDiffAfter: true)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
        )
    }

    private var footerBar: some View {
        HStack {
            if let img = model.diffResult?.highlightedImage {
                Button(L10n.t("复制差异图", "Copy Diff Image")) {
                    model.copyDiffImage(img)
                }
            }
            Text(model.diffCopyMessage ?? L10n.t("提示：可直接把 Finder 中的 PNG / PSD 拖入此窗口替换基准图", "Tip: Drag any PNG or PSD from Finder onto this window to replace the baseline"))
                .font(AirType.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.t("关闭", "Close")) { model.showDiffSheet = false }
                .buttonStyle(.borderedProminent)
                .tint(AirTheme.glacialBlue)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            guard let fileURL = url else { return }
            Task { @MainActor in
                model.loadBaseline(from: fileURL, openDiffAfter: true)
            }
        }
        return true
    }
}

/// Interactive horizontal split-curtain comparison view (baseline left vs current right).
private struct DiffCurtainCompareView: View {
    let baselineImage: CGImage
    let currentImage: CGImage
    @Binding var ratio: CGFloat

    var body: some View {
        GeometryReader { geo in
            let aspect = CGFloat(baselineImage.width) / max(1, CGFloat(baselineImage.height))
            let availW = max(1, geo.size.width - 24)
            let availH = max(1, geo.size.height - 24)
            let fitW = min(availW, availH * aspect)
            let fitH = fitW / max(0.01, aspect)
            let splitX = fitW * min(max(ratio, 0.02), 0.98)

            ZStack {
                ZStack(alignment: .leading) {
                    Image(decorative: currentImage, scale: 2)
                        .resizable()
                        .frame(width: fitW, height: fitH)

                    Image(decorative: baselineImage, scale: 2)
                        .resizable()
                        .frame(width: fitW, height: fitH)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: splitX, height: fitH)
                        }

                    // Divider line + drag handle
                    Rectangle()
                        .fill(AirTheme.glacialBlue)
                        .frame(width: 2, height: fitH)
                        .shadow(color: .black.opacity(0.35), radius: 3)
                        .offset(x: splitX - 1)

                    Circle()
                        .fill(AirTheme.glacialBlue)
                        .frame(width: 28, height: 28)
                        .overlay(
                            Image(systemName: "arrow.left.and.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                        )
                        .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
                        .offset(x: splitX - 14)

                    // Left / Right corner labels
                    HStack {
                        Text(L10n.t("基准图", "Baseline"))
                            .font(AirType.badge)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.black.opacity(0.62), in: Capsule())
                        Spacer()
                        Text(L10n.t("当前图", "Current"))
                            .font(AirType.badge)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.black.opacity(0.62), in: Capsule())
                    }
                    .padding(8)
                    .frame(width: fitW, height: fitH, alignment: .top)
                }
                .frame(width: fitW, height: fitH)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            ratio = min(max(value.location.x / max(1, fitW), 0.02), 0.98)
                        }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
