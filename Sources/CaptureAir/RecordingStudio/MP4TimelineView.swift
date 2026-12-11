import AppKit
import AVKit
import CaptureAirCore
import SwiftUI

struct MP4TimelineView: View {
    @Bindable var model: MP4StudioModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 12) {
                NativeVideoPlayerView(player: model.player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .onAppear { model.ensurePlaybackObserver() }
                    .onDisappear { model.player.pause() }

                AirInspectorSection(title: L10n.t("首尾裁剪与中间挖剪", "Trim & Mid-Cut"), icon: "scissors") {
                    let canTrim = model.duration >= 0.4
                    let maxStart = max(0.05, model.trimEnd - 0.1)
                    let minEnd = min(model.trimStart + 0.1, max(0.1, model.duration - 0.05))
                    VStack(spacing: 8) {
                        HStack {
                            Text(L10n.t("起点 \(MediaExporter.formatShortTime(model.trimStart))", "Start \(MediaExporter.formatShortTime(model.trimStart))"))
                                .font(.caption.monospacedDigit())
                                .frame(width: 84, alignment: .leading)
                            Slider(value: $model.trimStart, in: 0...maxStart)
                                .disabled(!canTrim)
                                .onChange(of: model.trimStart) { _, val in
                                    model.player.seek(to: CMTime(seconds: val, preferredTimescale: 600))
                                }
                            Text(L10n.t("终点 \(MediaExporter.formatShortTime(model.trimEnd))", "End \(MediaExporter.formatShortTime(model.trimEnd))"))
                                .font(.caption.monospacedDigit())
                                .frame(width: 84, alignment: .leading)
                            Slider(value: $model.trimEnd, in: minEnd...max(minEnd + 0.05, model.duration))
                                .disabled(!canTrim)
                                .onChange(of: model.trimEnd) { _, val in
                                    model.player.seek(to: CMTime(seconds: val, preferredTimescale: 600))
                                }
                        }

                        HStack(spacing: 8) {
                            Button {
                                model.markCutPointAtPlayhead()
                            } label: {
                                Label(
                                    model.pendingCutStart == nil
                                        ? L10n.t("标记挖剪起点", "Mark Cut Start")
                                        : L10n.t("设为挖剪终点", "Set Cut End"),
                                    systemImage: "scissors"
                                )
                            }
                            .controlSize(.small)

                            Button(L10n.t("快删当前 2 秒卡壳", "Quick Cut 2s")) {
                                model.cutTwoSecondsAtPlayhead()
                            }
                            .controlSize(.small)

                            Spacer()

                            if !model.cutRanges.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(model.cutRanges) { cut in
                                        HStack(spacing: 4) {
                                            Text(L10n.t("删 \(MediaExporter.formatShortTime(cut.startSeconds))–\(MediaExporter.formatShortTime(cut.endSeconds))", "Cut \(MediaExporter.formatShortTime(cut.startSeconds))–\(MediaExporter.formatShortTime(cut.endSeconds))"))
                                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                            Button {
                                                model.removeCutRange(id: cut.id)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.system(size: 11))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.red.opacity(0.12), in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AirInspectorSection(title: L10n.t("自动运镜（点击平滑放大）", "Auto-Zoom (Smooth Click Zoom)"), icon: "scope") {
                        HStack {
                            Toggle(L10n.t("启用自动放大（实时预览）", "Enable Auto-Zoom (Live)"), isOn: $model.autoZoomEnabled)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(model.clickEvents.isEmpty)
                                .onChange(of: model.autoZoomEnabled) { _, _ in
                                    model.refreshLivePreview()
                                }
                            Spacer()
                            Button {
                                model.addZoomPointAtCurrentPlayback()
                            } label: {
                                Label(L10n.t("加点", "Add"), systemImage: "plus.circle")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(AirTheme.glacialBlue)
                            .help(L10n.t("在当前播放位置手动添加一个运镜放大点", "Add a manual zoom point at the current playhead"))
                        }

                        if model.clickEvents.isEmpty {
                            Text(L10n.t("本次录制未捕获区域内鼠标点击，可点右上角「加点」在当前帧手动添加运镜焦点。", "No clicks captured in this region. Click Add above to insert a manual zoom point."))
                                .font(AirType.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 6) {
                                Text(L10n.t("已启用 \(model.enabledClickCount) / \(model.clickEvents.count) 个运镜点", "\(model.enabledClickCount) / \(model.clickEvents.count) zoom points active"))
                                    .font(AirType.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(L10n.t("全选", "All")) { model.setAllClickEvents(enabled: true) }
                                    .font(.system(size: 10.5))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(AirTheme.glacialBlue)
                                Text("·").font(.caption2).foregroundStyle(.tertiary)
                                Button(L10n.t("全关", "None")) { model.setAllClickEvents(enabled: false) }
                                    .font(.system(size: 10.5))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if model.autoZoomEnabled && !model.clickEvents.isEmpty {
                            Picker(L10n.t("默认放大倍率", "Default Zoom Scale"), selection: $model.autoZoomScale) {
                                Text("1.5×").tag(1.5)
                                Text("1.65×").tag(1.65)
                                Text("2.0×").tag(2.0)
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: model.autoZoomScale) { _, _ in
                                model.refreshLivePreview()
                            }

                            VStack(spacing: 5) {
                                ForEach(Array(model.clickEvents.enumerated()), id: \.element.id) { idx, click in
                                    clickEventRow(index: idx, click: click)
                                }
                            }
                        }
                    }

                    AirInspectorSection(title: L10n.t("演示美化背景与圆角", "Beautify Background & Corners"), icon: "sparkles.rectangle.stack") {
                        Toggle(L10n.t("启用渐变背景与圆角留白", "Gradient Background & Padding"), isOn: $model.beautifyEnabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .onChange(of: model.beautifyEnabled) { _, _ in
                                model.refreshLivePreview()
                            }

                        if model.beautifyEnabled {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 7) {
                                ForEach(BackgroundPreset.allCases.filter { $0 != .transparent }) { preset in
                                    let active = model.beautifyBackground == preset
                                    Button {
                                        model.beautifyBackground = preset
                                        model.refreshLivePreview()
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
                                                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(AirPressButtonStyle())
                                }
                            }
                        }
                    }

                    Text(model.currentRenderOptions.needsVideoReencode
                         ? L10n.t("实时预览与导出共享同一 GPU 管线，所见即所得；播放时自动跳过已挖剪片段。", "Preview and export share the same GPU pipeline; cut ranges are skipped during playback.")
                         : L10n.t("未启用画面增强：导出与复制走无损 Passthrough，秒级完成。", "No enhancements enabled: export & copy use fast lossless passthrough."))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
            }
            .frame(width: 300)
            .airGlassBar(fallback: .regularMaterial)
        }
    }

    @ViewBuilder
    private func clickEventRow(index: Int, click: RecordedClickEvent) -> some View {
        let isEditing = model.editingClickID == click.id
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    model.toggleClickEvent(id: click.id)
                } label: {
                    Image(systemName: click.isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(click.isEnabled ? AirTheme.glacialBlue : .secondary)
                }
                .buttonStyle(.plain)
                .help(click.isEnabled
                      ? L10n.t("点击暂时关闭此运镜点", "Click to disable this zoom point")
                      : L10n.t("点击启用此运镜点", "Click to enable this zoom point"))

                Button {
                    model.seekToClickEvent(click)
                } label: {
                    HStack(spacing: 4) {
                        Text("#\(index + 1)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(MediaExporter.formatShortTime(click.timestamp))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        Text(MP4StudioModel.focusRegionLabel(x: click.normalizedX, y: click.normalizedY))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        if let custom = click.customScale {
                            Text(String(format: "%.1f×", custom))
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(AirTheme.glacialBlue)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(click.isEnabled ? 1.0 : 0.45)
                .help(L10n.t("跳转到此运镜点实时预览", "Jump to this zoom point for live preview"))

                Button {
                    withAnimation(AirTheme.quickSpring) {
                        model.editingClickID = isEditing ? nil : click.id
                    }
                    model.seekToClickEvent(click)
                } label: {
                    Image(systemName: isEditing ? "slider.horizontal.3" : "scope")
                        .font(.system(size: 11))
                        .foregroundStyle(isEditing ? AirTheme.glacialBlue : .secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(L10n.t("微调此运镜点的焦点区域、倍率与时长", "Fine-tune focus area, zoom scale, and hold duration"))

                Button {
                    model.removeClickEvent(id: click.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(L10n.t("删除此点击运镜点", "Remove this zoom point"))
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(L10n.t("时刻", "Time")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        Button("-0.5s") { model.nudgeClickTimestamp(id: click.id, delta: -0.5) }
                            .controlSize(.mini)
                        Button("+0.5s") { model.nudgeClickTimestamp(id: click.id, delta: 0.5) }
                            .controlSize(.mini)
                        Spacer()
                        Text(L10n.t("停留", "Hold")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        ForEach([(0.7, L10n.t("短", "Short")), (1.15, L10n.t("中", "Med")), (2.1, L10n.t("长", "Long"))], id: \.0) { dur, title in
                            let sel = abs(click.holdDuration - dur) < 0.2
                            Button(title) {
                                model.updateClickHoldDuration(id: click.id, holdDuration: dur)
                            }
                            .font(.system(size: 10, weight: sel ? .semibold : .regular))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(sel ? AirTheme.glacialBlue.opacity(0.20) : Color.primary.opacity(0.06), in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 5) {
                        Text(L10n.t("倍率", "Zoom")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        ForEach([(nil as CGFloat?, L10n.t("全局", "Auto")), (1.4, "1.4×"), (1.7, "1.7×"), (2.1, "2.1×")], id: \.1) { val, title in
                            let sel = (val == nil && click.customScale == nil)
                                || (val != nil && click.customScale != nil && abs(val! - click.customScale!) < 0.06)
                            Button(title) {
                                model.updateClickScale(id: click.id, customScale: val)
                            }
                            .font(.system(size: 10, weight: sel ? .semibold : .regular))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(sel ? AirTheme.glacialBlue.opacity(0.20) : Color.primary.opacity(0.06), in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(L10n.t("焦点位置", "Focus")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        let anchors: [CGFloat] = [0.2, 0.5, 0.8]
                        VStack(spacing: 3) {
                            ForEach(anchors, id: \.self) { ay in
                                HStack(spacing: 3) {
                                    ForEach(anchors, id: \.self) { ax in
                                        let near = abs(click.normalizedX - ax) < 0.16 && abs(click.normalizedY - ay) < 0.16
                                        Button {
                                            model.updateClickFocus(id: click.id, normalizedX: ax, normalizedY: ay)
                                        } label: {
                                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                .fill(near ? AirTheme.glacialBlue : Color.primary.opacity(0.14))
                                                .frame(width: 24, height: 14)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        Spacer()
                    }
                }
                .padding(.top, 3)
                .padding(.leading, 18)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            (isEditing ? AirTheme.glacialBlue.opacity(0.08) : Color.primary.opacity(0.04)),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }
}

// MARK: - Native AppKit AVPlayerView (avoids _AVKit_SwiftUI runtime metadata crash)

private struct NativeVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
