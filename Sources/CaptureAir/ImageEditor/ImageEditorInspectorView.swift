import CaptureAirCore
import SwiftUI

struct ImageEditorInspectorView: View {
    @Bindable var model: ImageEditorModel
    var preferences: AppPreferences?
    let focusRequest: Int
    let onClose: () -> Void
    @FocusState private var firstControlFocused: Bool
    @State private var editingSlider: PartialKeyPath<ImageDocument.State>?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                AirInspectorSection(title: L10n.t("美化画布", "Beautify Canvas"), icon: "sparkles.rectangle.stack") {
                    Toggle(L10n.t("启用美化背景与圆角", "Background & Rounded Corners"), isOn: Binding(
                        get: { model.document.state.beautify.enabled },
                        set: { v in model.document.mutate { $0.beautify.enabled = v } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .focusable()
                    .focused($firstControlFocused)
                    .onKeyPress(keys: [.space, .return]) { _ in
                        model.document.mutate { $0.beautify.enabled.toggle() }
                        return .handled
                    }

                    if model.document.state.beautify.enabled {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 7) {
                            ForEach(BackgroundPreset.allCases) { preset in
                                let active = model.document.state.beautify.background == preset
                                Button {
                                    model.document.mutate { $0.beautify.background = preset }
                                } label: {
                                    VStack(spacing: 3) {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(AirTheme.gradient(for: preset))
                                            .frame(height: 28)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .strokeBorder(active ? AirTheme.glacialBlue : Color.primary.opacity(0.15),
                                                                  lineWidth: active ? 2 : 0.8)
                                            )
                                        Text(preset.title)
                                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                                            .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(AirPressButtonStyle())
                            }
                        }

                        sliderRow(
                            label: L10n.t("留白", "Padding"),
                            valueText: "\(Int(model.document.state.beautify.padding)) pt",
                            property: \.beautify.padding,
                            range: 16...120
                        )
                        sliderRow(
                            label: L10n.t("圆角", "Corner Radius"),
                            valueText: "\(Int(model.document.state.beautify.cornerRadius)) pt",
                            property: \.beautify.cornerRadius,
                            range: 0...32
                        )
                        sliderRow(
                            label: L10n.t("阴影", "Shadow"),
                            valueText: "\(Int(model.document.state.beautify.shadowRadius)) pt",
                            property: \.beautify.shadowRadius,
                            range: 0...48
                        )
                    }
                }

                AirInspectorSection(title: L10n.t("水印与胶片质感", "Watermark & Film"), icon: "wand.and.rays") {
                    Toggle(L10n.t("添加文字水印", "Text Watermark"), isOn: Binding(
                        get: { model.document.state.watermark.enabled },
                        set: { v in model.document.mutate { $0.watermark.enabled = v } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if model.document.state.watermark.enabled {
                        TextField(L10n.t("水印文字", "Watermark Text"), text: Binding(
                            get: { model.document.state.watermark.text },
                            set: { v in model.document.mutate { $0.watermark.text = v } }
                        ))
                        .textFieldStyle(.roundedBorder)

                        Picker(L10n.t("水印配色", "Watermark Tone"), selection: Binding(
                            get: { model.document.state.watermark.colorMode },
                            set: { v in model.document.mutate { $0.watermark.colorMode = v } }
                        )) {
                            ForEach(WatermarkColorMode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        sliderRow(
                            label: L10n.t("不透明度", "Opacity"),
                            valueText: "\(Int(model.document.state.watermark.opacity * 100))%",
                            property: \.watermark.opacity,
                            range: 0.10...0.90
                        )

                        sliderRow(
                            label: L10n.t("字号大小", "Size"),
                            valueText: "\(Int(model.document.state.watermark.scale * 100))%",
                            property: \.watermark.scale,
                            range: 0.6...2.0
                        )

                        Toggle(L10n.t("斜向平铺整张画面", "Tile Diagonally"), isOn: Binding(
                            get: { model.document.state.watermark.tiled },
                            set: { v in model.document.mutate { $0.watermark.tiled = v } }
                        ))
                        .controlSize(.small)
                    }

                    Divider().padding(.vertical, 2)

                    Toggle(L10n.t("复古胶片质感", "Retro Film Look"), isOn: Binding(
                        get: { model.document.state.retro.enabled },
                        set: { v in model.document.mutate { $0.retro.enabled = v } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if model.document.state.retro.enabled {
                        sliderRow(
                            label: L10n.t("强度", "Intensity"),
                            valueText: "\(Int(model.document.state.retro.intensity * 100))%",
                            property: \.retro.intensity,
                            range: 0.2...1.0
                        )
                    }
                }

                AirInspectorSection(title: L10n.t("导出与交付", "Export & Share"), icon: "square.and.arrow.up") {
                    if let preferences {
                        EditorExportPresetsView(model: model, preferences: preferences)
                    }
                    Picker(L10n.t("格式", "Format"), selection: $model.exportFormat) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if model.exportFormat == .jpeg {
                        sliderRow(
                            label: L10n.t("画质", "Quality"),
                            valueText: "\(Int(model.jpegQuality * 100))%",
                            value: $model.jpegQuality,
                            range: 0.5...1.0
                        )
                    }

                    Picker(L10n.t("缩放", "Scale"), selection: $model.exportScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    ImageEditorExportSummary(model: model)

                    HStack(spacing: 8) {
                        Button(L10n.t("另存为…", "Save As…")) { model.saveAs() }
                            .frame(maxWidth: .infinity)
                            .disabled(model.exportJob.isRunning)
                        Button(L10n.t("复制路径", "Copy Path")) { model.copyTempPath() }
                            .frame(maxWidth: .infinity)
                    }
                    Button {
                        model.copyMarkdownReference()
                    } label: {
                        Label(L10n.t("保存并复制 Markdown", "Save & Copy Markdown"), systemImage: "doc.richtext")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(model.exportJob.isRunning)

                    if model.isLongImage {
                        Menu {
                            Button {
                                model.exportSlicedPages(preset: .wechatHD)
                            } label: {
                                Label(L10n.t("微信 / 聊天高清多图（防压缩）", "Chat HD Multi-Image"), systemImage: "message")
                            }
                            Button {
                                model.exportSlicedPages(preset: .vertical3x4)
                            } label: {
                                Label(L10n.t("3:4 竖版多图（小红书 / 社交）", "3:4 Vertical Pages"), systemImage: "rectangle.portrait.on.rectangle.portrait")
                            }
                            Button {
                                model.exportSlicedPages(preset: .slides16x9)
                            } label: {
                                Label(L10n.t("16:9 横页多图（PPT / 演示）", "16:9 Slide Pages"), systemImage: "rectangle.on.rectangle")
                            }
                            Divider()
                            Button {
                                model.exportSlicedPDF(preset: .documentA4)
                            } label: {
                                Label(L10n.t("导出避字分页 PDF（A4）", "Export Multi-Page PDF (A4)"), systemImage: "doc.richtext.fill")
                            }
                        } label: {
                            Label(L10n.t("长图智能避字分段导出…", "Smart Split Long Image…"), systemImage: "scissors")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(model.exportJob.isRunning)
                        .help(L10n.t("自动寻找行间空白处切分长图，避免文字被腰斩，解决微信/PPT 压糊问题", "Splits long images at inter-line whitespace gaps to avoid cutting text and chat compression"))
                    }
                }

                if let redactionStyle = model.selectedRedactionStyle {
                    HStack(spacing: 2) {
                        ForEach(AnnotationLayer.RedactionStyle.allCases) { style in
                            let active = redactionStyle == style
                            Button {
                                model.switchSelectedRedactionStyle(style)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: style.symbol)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(style.title)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(active ? AirTheme.activePillInk(scheme) : .secondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .airSelectionLens(
                                    active: active, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous),
                                    scheme: scheme
                                )
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("一键切换脱敏方式：\(style.title)", "Switch Redaction Style: \(style.title)"))
                        }
                    }
                    .padding(3)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if model.selectedLayerID != nil {
                    Button(role: .destructive) {
                        model.deleteSelectedLayer()
                    } label: {
                        Label(L10n.t("删除当前选中标注", "Delete Selected Annotation"), systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(14)
        }
        .onChange(of: focusRequest, initial: true) { _, request in
            if request != 0 {
                DispatchQueue.main.async { firstControlFocused = true }
            }
        }
        .onKeyPress(.escape) { onClose(); return .handled }
        .onDisappear {
            if editingSlider != nil { model.document.finishContinuousEdit() }
        }
    }

    private func sliderRow(label: String, valueText: String,
                           property: WritableKeyPath<ImageDocument.State, CGFloat>, range: ClosedRange<Double>) -> some View {
        sliderRow(label: label, valueText: valueText, value: Binding(
            get: { Double(model.document.state[keyPath: property]) },
            set: { value in
                if editingSlider == property {
                    model.document.mutateContinuously { $0[keyPath: property] = CGFloat(value) }
                } else {
                    model.document.mutate { $0[keyPath: property] = CGFloat(value) }
                }
            }
        ), range: range) { editing in
            if editing {
                model.document.finishContinuousEdit()
                editingSlider = property
            } else if editingSlider == property {
                model.document.finishContinuousEdit()
                editingSlider = nil
            }
        }
    }

    private func sliderRow(label: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>,
                           onEditingChanged: @escaping (Bool) -> Void = { _ in }) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(label).font(AirType.caption).foregroundStyle(.secondary)
                Spacer()
                Text(valueText).font(AirType.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, onEditingChanged: onEditingChanged)
                .accessibilityLabel(label)
                .accessibilityValue(valueText)
                .controlSize(.small)
                .focusable()
                .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
                    let step = (range.upperBound - range.lowerBound) / 40
                    let next = value.wrappedValue + (key.key == .leftArrow ? -step : step)
                    value.wrappedValue = min(range.upperBound, max(range.lowerBound, next))
                    return .handled
                }
        }
    }
}
