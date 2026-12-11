import CaptureAirCore
import SwiftUI

struct SuperActionStepParametersView: View {
    let step: SuperActionStepKind
    var availableShortcuts: [String] = []
    var isLoadingShortcuts: Bool = false
    var onRefreshShortcuts: () -> Void = {}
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
        case .runShortcut(let name, let outputMode, let timeoutSeconds):
            shortcutEditor(name: name, outputMode: outputMode, timeoutSeconds: timeoutSeconds)
        case .runShellScript(let shell, let script, let outputMode, let timeoutSeconds):
            shellScriptEditor(shell: shell, script: script, outputMode: outputMode, timeoutSeconds: timeoutSeconds)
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

    private func shortcutEditor(
        name: String,
        outputMode: SuperActionExternalOutputMode,
        timeoutSeconds: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(L10n.t("快捷指令", "Shortcut"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
                TextField(
                    L10n.t("输入或从右侧选择本机快捷指令名称", "Enter or pick an installed macOS Shortcut"),
                    text: Binding(
                        get: { name },
                        set: { onUpdateStep(.runShortcut(name: $0, outputMode: outputMode, timeoutSeconds: timeoutSeconds)) }
                    )
                )
                .textFieldStyle(.roundedBorder)

                Menu {
                    if availableShortcuts.isEmpty {
                        Text(L10n.t("未检测到快捷指令", "No Shortcuts found"))
                    } else {
                        ForEach(availableShortcuts, id: \.self) { item in
                            Button(item) {
                                onUpdateStep(.runShortcut(name: item, outputMode: outputMode, timeoutSeconds: timeoutSeconds))
                            }
                        }
                    }
                } label: {
                    Label(L10n.t("选择", "Pick"), systemImage: "chevron.down")
                        .font(.caption)
                }
                .fixedSize()

                Button {
                    onRefreshShortcuts()
                } label: {
                    if isLoadingShortcuts {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                }
                .buttonStyle(.borderless)
                .help(L10n.t("刷新本机 macOS 快捷指令列表", "Refresh installed macOS Shortcuts"))
            }

            HStack(spacing: 12) {
                Text(L10n.t("输出模式", "Output"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
                Picker(L10n.t("输出模式", "Output"), selection: Binding(
                    get: { outputMode },
                    set: { onUpdateStep(.runShortcut(name: name, outputMode: $0, timeoutSeconds: timeoutSeconds)) }
                )) {
                    ForEach(SuperActionExternalOutputMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Spacer(minLength: 4)

                Stepper(
                    L10n.t("超时 \(timeoutSeconds)s", "Timeout \(timeoutSeconds)s"),
                    value: Binding(
                        get: { timeoutSeconds },
                        set: { onUpdateStep(.runShortcut(name: name, outputMode: outputMode, timeoutSeconds: $0)) }
                    ),
                    in: 5...120,
                    step: 5
                )
                .font(.caption)
                .controlSize(.small)
            }

            Text(L10n.t(
                "通过系统 /usr/bin/shortcuts 传入当前图片或文本；选择「接收文本/图片输出」后可将快捷指令的返回值继续传给下一步。",
                "Runs via /usr/bin/shortcuts with the current image or text. Choose Capture Text/Image to feed the Shortcut's result into the next step."
            ))
            .font(AirType.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func shellScriptEditor(
        shell: SuperActionShellKind,
        script: String,
        outputMode: SuperActionExternalOutputMode,
        timeoutSeconds: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Text(L10n.t("解释器", "Shell"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                Picker(L10n.t("解释器", "Shell"), selection: Binding(
                    get: { shell },
                    set: { onUpdateStep(.runShellScript(shell: $0, script: script, outputMode: outputMode, timeoutSeconds: timeoutSeconds)) }
                )) {
                    ForEach(SuperActionShellKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)

                Spacer(minLength: 4)

                Stepper(
                    L10n.t("超时 \(timeoutSeconds)s", "Timeout \(timeoutSeconds)s"),
                    value: Binding(
                        get: { timeoutSeconds },
                        set: { onUpdateStep(.runShellScript(shell: shell, script: script, outputMode: outputMode, timeoutSeconds: $0)) }
                    ),
                    in: 5...120,
                    step: 5
                )
                .font(.caption)
                .controlSize(.small)
            }

            HStack(spacing: 12) {
                Text(L10n.t("输出模式", "Output"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                Picker(L10n.t("输出模式", "Output"), selection: Binding(
                    get: { outputMode },
                    set: { onUpdateStep(.runShellScript(shell: shell, script: script, outputMode: $0, timeoutSeconds: timeoutSeconds)) }
                )) {
                    ForEach(SuperActionExternalOutputMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            TextEditor(text: Binding(
                get: { script },
                set: { onUpdateStep(.runShellScript(shell: shell, script: $0, outputMode: outputMode, timeoutSeconds: timeoutSeconds)) }
            ))
            .font(.system(size: 12, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(minHeight: 84, maxHeight: 140)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))

            Text(L10n.t(
                "环境变量：$CAPTURE_AIR_IMAGE_PATH（图片）、$CAPTURE_AIR_TEXT_PATH（文本/stdin）、$CAPTURE_AIR_OUTPUT_PATH（输出文件）、$CAPTURE_AIR_SOURCE_APP（来源应用）。接收文本时读取 stdout 或输出文件。",
                "Env vars: $CAPTURE_AIR_IMAGE_PATH, $CAPTURE_AIR_TEXT_PATH (also stdin), $CAPTURE_AIR_OUTPUT_PATH, $CAPTURE_AIR_SOURCE_APP. Capture Text reads output file or stdout."
            ))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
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
