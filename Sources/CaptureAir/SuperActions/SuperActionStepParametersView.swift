import CaptureAirCore
import SwiftUI

struct SuperActionStepParametersView: View {
    let step: SuperActionStepKind
    let onUpdateStep: (SuperActionStepKind) -> Void

    @ViewBuilder
    var body: some View {
        switch step {
        case .beautify(let style):
            beautifyEditor(style)
        case .watermark(let wm):
            watermarkEditor(wm)
        case .retro(let retro):
            retroEditor(retro)
        case .ocr(let mode):
            ocrEditor(mode)
        case .openInAI(let presetTitle):
            aiEditor(presetTitle)
        default:
            EmptyView()
        }
    }

    private func beautifyEditor(_ style: BeautifyStyle) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("背景渐变风格", "Background Style")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(BackgroundPreset.allCases) { preset in
                    let active = style.background == preset
                    Button {
                        var next = style
                        next.enabled = true
                        next.background = preset
                        onUpdateStep(.beautify(next))
                    } label: {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(AirTheme.gradient(for: preset))
                                .frame(height: 24)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(active ? AirTheme.glacialBlue : Color.primary.opacity(0.15), lineWidth: active ? 2 : 0.8)
                                )
                            Text(preset.title)
                                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                        }
                    }
                    .buttonStyle(AirPressButtonStyle())
                }
            }

            HStack(spacing: 14) {
                compactSlider(label: L10n.t("留白", "Padding"), valueText: "\(Int(style.padding)) pt", value: Binding(
                    get: { Double(style.padding) },
                    set: { v in var n = style; n.enabled = true; n.padding = CGFloat(v); onUpdateStep(.beautify(n)) }
                ), range: 16...120)

                compactSlider(label: L10n.t("圆角", "Radius"), valueText: "\(Int(style.cornerRadius)) pt", value: Binding(
                    get: { Double(style.cornerRadius) },
                    set: { v in var n = style; n.enabled = true; n.cornerRadius = CGFloat(v); onUpdateStep(.beautify(n)) }
                ), range: 0...32)

                compactSlider(label: L10n.t("阴影", "Shadow"), valueText: "\(Int(style.shadowRadius)) pt", value: Binding(
                    get: { Double(style.shadowRadius) },
                    set: { v in var n = style; n.enabled = true; n.shadowRadius = CGFloat(v); onUpdateStep(.beautify(n)) }
                ), range: 0...48)
            }
        }
    }

    private func watermarkEditor(_ wm: WatermarkStyle) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text(L10n.t("水印文字", "Text"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                TextField(L10n.t("输入自定义水印内容", "Enter custom watermark text"), text: Binding(
                    get: { wm.text },
                    set: { v in var n = wm; n.enabled = true; n.text = v; onUpdateStep(.watermark(n)) }
                ))
                .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 10) {
                Text(L10n.t("配色", "Style"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                Picker(L10n.t("配色", "Style"), selection: Binding(
                    get: { wm.colorMode },
                    set: { v in var n = wm; n.enabled = true; n.colorMode = v; onUpdateStep(.watermark(n)) }
                )) {
                    ForEach(WatermarkColorMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)

                Spacer()

                Toggle(L10n.t("斜向平铺整张画面", "Tile diagonally"), isOn: Binding(
                    get: { wm.tiled },
                    set: { v in var n = wm; n.enabled = true; n.tiled = v; onUpdateStep(.watermark(n)) }
                ))
                .controlSize(.small)
            }

            HStack(spacing: 16) {
                compactSlider(label: L10n.t("不透明度", "Opacity"), valueText: "\(Int((wm.opacity * 100).rounded()))%", value: Binding(
                    get: { Double(wm.opacity) },
                    set: { v in var n = wm; n.enabled = true; n.opacity = CGFloat(v); onUpdateStep(.watermark(n)) }
                ), range: 0.10...0.90)

                compactSlider(label: L10n.t("字号大小", "Size"), valueText: "\(Int((wm.scale * 100).rounded()))%", value: Binding(
                    get: { Double(wm.scale) },
                    set: { v in var n = wm; n.enabled = true; n.scale = CGFloat(v); onUpdateStep(.watermark(n)) }
                ), range: 0.6...2.0)
            }
        }
    }

    private func retroEditor(_ retro: RetroStyle) -> some View {
        compactSlider(label: L10n.t("胶片颗粒与暗角强度", "Film Grain & Vignette"), valueText: "\(Int((retro.intensity * 100).rounded()))%", value: Binding(
            get: { Double(retro.intensity) },
            set: { v in onUpdateStep(.retro(RetroStyle(enabled: true, intensity: CGFloat(v)))) }
        ), range: 0.2...1.0)
    }

    private func ocrEditor(_ mode: OCRReadingMode) -> some View {
        HStack(spacing: 10) {
            Text(L10n.t("输出排版", "Format"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker(L10n.t("输出排版", "Format"), selection: Binding(
                get: { mode },
                set: { onUpdateStep(.ocr($0)) }
            )) {
                ForEach(OCRReadingMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func aiEditor(_ presetTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(L10n.t("预设 / 指令", "Preset"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 66, alignment: .leading)
                TextField(L10n.t("输入 AI 模板名称或指令", "Enter AI preset name or prompt"), text: Binding(
                    get: { presetTitle },
                    set: { onUpdateStep(.openInAI(presetTitle: $0)) }
                ))
                .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 6) {
                ForEach([
                    L10n.t("解释图片", "Explain Screenshot"),
                    L10n.t("提取要点", "Key Takeaways"),
                    L10n.t("代码解释与排查", "Explain & Debug Code"),
                    L10n.t("概括会议", "Summarize Notes")
                ], id: \.self) { chip in
                    Button(chip) {
                        onUpdateStep(.openInAI(presetTitle: chip))
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func compactSlider(label: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(AirType.caption).foregroundStyle(.secondary)
                Spacer()
                Text(valueText).font(AirType.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }
}
