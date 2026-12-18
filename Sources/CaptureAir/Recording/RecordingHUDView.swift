import AppKit
import CaptureAirCore
import Observation
import SwiftUI

@MainActor
@Observable
final class RecordingHUDState {
    var phase: String = L10n.t("准备中…", "Preparing…")
    var elapsedSeconds: Double = 0
    var isPaused = false
    var isFinalizing = false
    var markerCount = 0
    var statusNote: String?
    var format: RecordingFormat = .mp4
    var isSystemAudioEnabled = false
    var isMicrophoneEnabled = false
    var isMouseTrailEnabled = false
    var isKeystrokesEnabled = false
    var isWebcamEnabled = false
    var isAudioToggling = false
    var isCollapsed = false
}

final class RecordingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.withAlphaComponent(0.9).setStroke()
        let line = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        line.lineWidth = 2
        line.stroke()
    }
}

struct RecordingHUDView: View {
    let state: RecordingHUDState
    let toggleSystemAudio: () -> Void
    let toggleMicrophone: () -> Void
    let toggleMouseTrail: () -> Void
    let toggleKeystrokes: () -> Void
    let toggleWebcam: () -> Void
    let togglePause: () -> Void
    let addMarker: () -> Void
    let takeSnapshot: () -> Void
    let toggleCollapse: () -> Void
    let stop: () -> Void
    let cancel: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Namespace private var glassNS

    var body: some View {
        AirGlassContainer(spacing: 8) {
            if state.isCollapsed {
                collapsedBody
                    .airGlassID("RecordingHUD", in: glassNS)
            } else {
                expandedBody
                    .airGlassID("RecordingHUD", in: glassNS)
            }
        }
    }

    private var collapsedBody: some View {
        AirFloatingChrome(cornerRadius: 23, padding: 7) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 7) {
                    AirPanelDragGrip(height: 30, onDoubleClick: toggleCollapse)
                    AirLiveDot(color: state.isPaused ? AirTheme.adaptiveAmber : .red, pulsing: !state.isPaused && !state.isFinalizing)
                        .allowsHitTesting(false)
                    Text(MediaExporter.formatShortTime(state.elapsedSeconds))
                        .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                        .frame(width: 46, alignment: .leading)
                        .allowsHitTesting(false)

                    AirIconButton(
                        icon: "chevron.down.circle",
                        title: L10n.t("展开录屏控制条", "Expand Recording Controls"),
                        size: CGSize(width: 28, height: 28),
                        iconSize: 14,
                        action: toggleCollapse
                    )

                    Button(action: stop) {
                        Text(L10n.t("完成", "Done"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Color(red: 0.84, green: 0.16, blue: 0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(AirPressButtonStyle())
                    .disabled(state.isFinalizing)
                    .help(L10n.t("结束录屏", "Stop Recording"))
                }
            }
            .frame(width: 200, height: 32)
        }
        .fixedSize()
    }

    private var expandedBody: some View {
        AirFloatingChrome(cornerRadius: 15, padding: 10) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 7) {
                    AirPanelDragGrip(height: 32, onDoubleClick: toggleCollapse)

                    AirLiveDot(color: state.isPaused ? AirTheme.adaptiveAmber : .red, pulsing: !state.isPaused && !state.isFinalizing)
                        .allowsHitTesting(false)
                    Text(MediaExporter.formatShortTime(state.elapsedSeconds))
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                        .frame(width: 48, alignment: .leading)
                        .allowsHitTesting(false)
                    Text(state.statusNote ?? state.phase)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme, emphasized: false))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)

                    if state.format == .mp4 {
                        AirIconButton(
                            icon: state.isSystemAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                            title: state.isSystemAudioEnabled
                                ? L10n.t("系统声音：录制中（点击静音）", "System Audio: On (Click to Mute)")
                                : L10n.t("系统声音：已关闭（点击开启）", "System Audio: Off (Click to Enable)"),
                            isSelected: state.isSystemAudioEnabled,
                            size: CGSize(width: 30, height: 30),
                            action: toggleSystemAudio
                        )

                        AirIconButton(
                            icon: state.isMicrophoneEnabled ? "mic.fill" : "mic.slash.fill",
                            title: state.isMicrophoneEnabled
                                ? L10n.t("麦克风：录制中（点击静音）", "Microphone: On (Click to Mute)")
                                : L10n.t("麦克风：已关闭（点击开启）", "Microphone: Off (Click to Enable)"),
                            isSelected: state.isMicrophoneEnabled,
                            isDisabled: state.isAudioToggling,
                            size: CGSize(width: 30, height: 30),
                            action: toggleMicrophone
                        )
                    }

                    AirIconButton(
                        icon: "cursorarrow.motionlines",
                        title: state.isMouseTrailEnabled
                            ? L10n.t("鼠标轨迹：已开启（点击关闭）", "Mouse Trail: On (Click to Disable)")
                            : L10n.t("鼠标轨迹：已关闭（点击开启）", "Mouse Trail: Off (Click to Enable)"),
                        isSelected: state.isMouseTrailEnabled,
                        size: CGSize(width: 30, height: 30),
                        action: toggleMouseTrail
                    )

                    AirIconButton(
                        icon: "command",
                        title: state.isKeystrokesEnabled
                            ? L10n.t("快捷键按键提示：已开启（点击关闭）", "Keystrokes HUD: On (Click to Disable)")
                            : L10n.t("快捷键按键提示：已关闭（点击开启）", "Keystrokes HUD: Off (Click to Enable)"),
                        isSelected: state.isKeystrokesEnabled,
                        size: CGSize(width: 30, height: 30),
                        action: toggleKeystrokes
                    )

                    AirIconButton(
                        icon: state.isWebcamEnabled ? "video.fill" : "video.slash.fill",
                        title: state.isWebcamEnabled
                            ? L10n.t("摄像头画中画：已开启（点击关闭）", "Webcam PiP: On (Click to Disable)")
                            : L10n.t("摄像头画中画：已关闭（点击开启）", "Webcam PiP: Off (Click to Enable)"),
                        isSelected: state.isWebcamEnabled,
                        size: CGSize(width: 30, height: 30),
                        action: toggleWebcam
                    )

                    hudDivider

                    AirIconButton(
                        icon: state.isPaused ? "play.fill" : "pause.fill",
                        title: state.isPaused ? L10n.t("恢复录制", "Resume Recording") : L10n.t("暂停录制", "Pause Recording"),
                        size: CGSize(width: 30, height: 30),
                        action: togglePause
                    )

                    if state.format == .mp4 {
                        Button(action: addMarker) {
                            HStack(spacing: 4) {
                                Image(systemName: "flag.fill").font(.system(size: 11.5))
                                Text("\(state.markerCount)")
                                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                    .frame(minWidth: 12, alignment: .trailing)
                            }
                            .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                            .background(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                        }
                        .buttonStyle(AirPressButtonStyle())
                        .help(L10n.t("添加步骤标记 (⌥⇧M)", "Add Step Marker (⌥⇧M)"))
                    }

                    AirIconButton(icon: "camera", title: L10n.t("抓取当前帧截图", "Capture Frame Snapshot"), size: CGSize(width: 30, height: 30), action: takeSnapshot)

                    hudDivider

                    AirIconButton(
                        icon: "minus",
                        title: L10n.t("收起为迷你胶囊（可拖动）", "Collapse to Mini Pill (Draggable)"),
                        size: CGSize(width: 28, height: 30),
                        iconSize: 13,
                        action: toggleCollapse
                    )

                    Button(action: cancel) {
                        Text(L10n.t("取消", "Cancel"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(AirPressButtonStyle())

                    Button(action: stop) {
                        Text(L10n.t("完成", "Done"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Color(red: 0.84, green: 0.16, blue: 0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(AirPressButtonStyle())
                }
            }
            .disabled(state.isFinalizing)
            .frame(width: state.format == .mp4 ? 720 : 624, height: 36)
        }
        .fixedSize()
    }

    private var hudDivider: some View {
        Rectangle()
            .fill(AirTheme.floatingInk(scheme).opacity(0.16))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 2)
            .allowsHitTesting(false)
    }
}
