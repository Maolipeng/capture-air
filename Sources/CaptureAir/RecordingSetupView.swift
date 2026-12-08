import AppKit
import AVFoundation
import CaptureAirCore
import Carbon
import CoreImage
import CoreMedia
import Observation
import ScreenCaptureKit
import SwiftUI

// MARK: - Pre-Recording Setup Sheet

struct RecordingSetupView: View {
    @State var options: RecordingOptions
    let targetSummary: String
    let onStart: (RecordingOptions) -> Void
    let onCancel: () -> Void

    @State private var microphones: [AudioInputDevice] = AudioInputDevice.availableMicrophones()
    @State private var micAuthStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((options.format == .gif ? AirTheme.glacialBlue : Color.red).opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: options.format == .gif ? "photo.stack" : "record.circle.fill")
                        .foregroundStyle(options.format == .gif ? AirTheme.glacialBlue : .red)
                        .font(.system(size: 20, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(options.format == .gif
                         ? L10n.t("准备录制 GIF 动图", "GIF Recording Setup")
                         : L10n.t("屏幕录制控制台", "Screen Recording Setup"))
                        .font(AirType.windowTitle)
                    Text(targetSummary)
                        .font(AirType.captionMedium.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(AirTheme.trayFill(scheme), in: Capsule())
                }
                Spacer()
            }

            if options.format == .mp4 {
                AirInspectorSection(title: L10n.t("声音与麦克风（可选，录制中也可随时开关）", "Audio & Microphone (toggleable anytime)"), icon: "waveform") {
                    Toggle(isOn: $options.captureSystemAudio) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.t("录制系统声音", "System Audio"))
                            Text(L10n.t("捕获电脑播放的音视频与会议声音（自动排除\(L10n.appName)提示音）", "Capture system media & meetings (excludes \(L10n.appName) sounds)"))
                                .font(AirType.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if #available(macOS 15.0, *) {
                        Divider()
                        Toggle(isOn: $options.captureMicrophone) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(L10n.t("录制麦克风旁白", "Microphone Narration"))
                                Text(L10n.t("与系统声音自动混音输出单轨立体声，微信/飞书/QuickTime 均可正常播放", "Auto-mixed into a single stereo track for universal playback"))
                                    .font(AirType.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if options.captureMicrophone {
                            HStack {
                                Text(L10n.t("输入设备", "Input Device"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker(L10n.t("麦克风设备", "Microphone"), selection: $options.microphoneDeviceID) {
                                    Text(L10n.t("跟随系统默认", "System Default")).tag("")
                                    ForEach(microphones) { mic in
                                        Text(mic.name).tag(mic.id)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 210)
                            }

                            if micAuthStatus == .denied || micAuthStatus == .restricted {
                                HStack(spacing: 8) {
                                    Label(L10n.t("麦克风权限未开启", "Microphone permission denied"), systemImage: "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                    Spacer()
                                    Button(L10n.t("前往系统设置", "Open System Settings")) {
                                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                            NSWorkspace.shared.open(url)
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    } else {
                        Text(L10n.t("麦克风录制需要 macOS 15 或更高版本，当前系统支持录制系统声音。", "Microphone recording requires macOS 15+. System audio is supported."))
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                AirInspectorSection(title: L10n.t("GIF 录制说明", "GIF Recording Notes"), icon: "photo.stack") {
                    Text(L10n.t("GIF 默认无声、10 fps、长边上限 960 px、最长 20 秒，录制完成后可裁切区间并一键复制。", "GIF records muted at 10 fps, up to 960 px max edge and 20s duration. Trim and copy right after."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            AirInspectorSection(title: L10n.t("画质与辅助", "Quality & Overlays"), icon: "slider.horizontal.3") {
                if options.format == .mp4 {
                    HStack {
                        Text(L10n.t("输出画质", "Output Quality"))
                        Spacer()
                        Picker(L10n.t("输出画质", "Output Quality"), selection: $options.quality) {
                            ForEach(RecordingQuality.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                    }
                }
                Toggle(L10n.t("显示鼠标移动轨迹（渐隐拖尾，直接录进画面）", "Show mouse trail (fading ribbon baked into video)"), isOn: $options.showMouseTrail)
                Toggle(L10n.t("显示鼠标点击波纹高亮（左键蓝色 / 右键橙色）", "Show click ripples (blue left-click / amber right-click)"), isOn: $options.showClickRipple)
                Toggle(L10n.t("显示快捷键按键提示（仅组合键与功能键，不记录打字）", "Show shortcut keystrokes (modifiers & function keys only)"), isOn: $options.showKeystrokes)
                Toggle(L10n.t("开启摄像头圆形画中画（可拖拽角落与切圆/方）", "Show webcam PiP bubble (draggable, circle/rect)"), isOn: $options.showWebcam)
                Toggle(L10n.t("录制期间自动隐藏桌面图标（停录自动恢复）", "Hide desktop icons while recording (auto-restored)"), isOn: $options.hideDesktopIcons)
                HStack {
                    Text(L10n.t("开始前倒计时", "Countdown"))
                    Spacer()
                    Picker(L10n.t("开始前倒计时", "Countdown"), selection: $options.countdownSeconds) {
                        Text(L10n.t("立即开始", "Instant")).tag(0)
                        Text(L10n.t("3 秒", "3s")).tag(3)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                }
            }

            HStack {
                if options.format == .mp4 {
                    Text(L10n.t("录屏中可点悬浮条喇叭 / 麦克风按钮实时开关", "Toggle audio & mic live from the floating HUD"))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.t("取消", "Cancel"), action: onCancel)
                Button(L10n.t("开始录制", "Start Recording")) { onStart(options) }
                    .buttonStyle(.borderedProminent)
                    .tint(options.format == .gif ? AirTheme.glacialBlue : .red)
            }
        }
        .padding(18)
        .frame(width: 470)
        .onAppear {
            microphones = AudioInputDevice.availableMicrophones()
            micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        }
    }
}
