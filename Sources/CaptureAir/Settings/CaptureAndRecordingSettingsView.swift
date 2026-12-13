import AppKit
import CaptureAirCore
import SwiftUI

struct CaptureAndRecordingSettingsView: View {
    @Bindable var preferences: AppPreferences

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func dockRow(_ tab: QuickCaptureTab) -> some View {
        let index = preferences.dockOrder.firstIndex(of: tab) ?? 0
        return HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { preferences.isDockTabVisible(tab) },
                set: { preferences.setDockTab(tab, visible: $0) }
            )) {
                Label(tab.title, systemImage: tab.icon)
            }
            .toggleStyle(.checkbox)
            .disabled(preferences.visibleCaptureModeTabs == [tab])
            Spacer()
            Text(tab.shortcutDigit).foregroundStyle(.secondary).monospacedDigit()
            ForEach([-1, 1], id: \.self) { delta in
                AirIconButton(icon: delta < 0 ? "chevron.up" : "chevron.down",
                              title: (delta < 0 ? L10n.t("上移", "Move up") : L10n.t("下移", "Move down")) + " " + tab.title,
                              isDisabled: !preferences.dockOrder.indices.contains(index + delta),
                              size: CGSize(width: 24, height: 24)) {
                    guard let current = preferences.dockOrder.firstIndex(of: tab),
                          preferences.dockOrder.indices.contains(current + delta) else { return }
                    withAnimation(reduceMotion ? nil : AirTheme.quickSpring) {
                        preferences.dockOrder.swapAt(current, current + delta)
                    }
                }
            }
        }
        .font(AirType.control)
    }

    var body: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("截图行为", "Screenshot Behavior"), icon: "camera.viewfinder") {
                Toggle(L10n.t("截图中包含鼠标指针", "Include mouse pointer in screenshots"), isOn: $preferences.captureIncludeCursor)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("截图完成时播放快门声", "Play shutter sound after capture"), isOn: $preferences.captureShutterSound)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("框选时显示全屏十字辅助线", "Show full-screen crosshair guides while selecting"), isOn: $preferences.captureCrosshairGuides)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("窗口截图保留阴影（透明背景）", "Keep window shadow in window screenshots"), isOn: $preferences.windowCaptureShadow)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("单击窗口后直接复制（跳过确认步骤）", "Copy immediately after clicking a window"), isOn: $preferences.windowClickToOutput)
                    .font(AirType.rowTitle)
                Divider()
                SettingsRow(L10n.t("延时截图秒数", "Delayed capture seconds")) {
                    Picker(L10n.t("延时截图秒数", "Delayed capture seconds"), selection: $preferences.captureDelaySeconds) {
                        ForEach([3, 5, 10], id: \.self) { Text("\($0)s").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                }
            }
            .settingsSearchTarget(.screenshot)

            AirInspectorSection(title: L10n.t("截图模式切换条与多屏", "Mode Bar & Multi-Display"), icon: "dock.rectangle") {
                Toggle(L10n.t("截图时显示快捷模式切换条", "Show quick mode bar while capturing"), isOn: $preferences.showCaptureModeDock)
                    .font(AirType.rowTitle)

                if preferences.showCaptureModeDock {
                    Divider()
                    SettingsRow(L10n.t("默认停靠位置", "Default Dock Position")) {
                        Picker(L10n.t("默认停靠位置", "Default Dock Position"), selection: $preferences.captureModeDockPosition) {
                            ForEach(CaptureModeDockPosition.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                    Divider()
                    HStack {
                        Toggle(L10n.t("记住手动拖动后的位置", "Remember dragged position"), isOn: $preferences.captureModeDockRememberDrag)
                            .font(AirType.rowTitle)
                        Spacer()
                        if preferences.hasCustomModeDockOrigin {
                            Button(L10n.t("恢复默认位置", "Reset Position")) {
                                preferences.resetCaptureModeDockCustomPosition()
                            }
                            .controlSize(.small)
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("主切换条显示的模式（取消勾选后自动收纳进「更多 ▾」）", "Primary bar modes (unchecked modes move to the More menu)"))
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                        ForEach(preferences.dockOrder) { tab in
                            dockRow(tab)
                        }
                        Button(L10n.t("恢复默认顺序", "Reset Order")) {
                            preferences.dockOrder = QuickCaptureTab.allCases
                        }
                        .controlSize(.small)
                        .disabled(preferences.dockOrder == QuickCaptureTab.allCases)
                    }
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "display.2")
                        .foregroundStyle(AirTheme.glacialBlue)
                    Text(L10n.t("已自动支持多屏同步冻结与跨屏拖选拼接（自动对齐 Retina 与外接屏 DPI）", "Multi-display freeze and cross-screen stitching enabled automatically (aligns Retina & external DPI)."))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .settingsSearchTarget(.modeBar)

            AirInspectorSection(title: L10n.t("屏幕录制默认项", "Recording Defaults"), icon: "record.circle") {
                Toggle(L10n.t("默认录制系统声音", "Record system audio by default"), isOn: $preferences.recordSystemAudio)
                    .font(AirType.rowTitle)
                    .settingsSearchTarget(.recordingAudio)
                if #available(macOS 15.0, *) {
                    Divider()
                    Toggle(L10n.t("默认录制麦克风旁白", "Record microphone by default"), isOn: $preferences.recordMicrophone)
                        .font(AirType.rowTitle)
                        .settingsSearchTarget(.microphone)
                    if preferences.recordMicrophone {
                        let mics = AudioInputDevice.availableMicrophones()
                        SettingsRow(L10n.t("默认麦克风设备", "Default Microphone")) {
                            Picker(L10n.t("默认麦克风设备", "Default Microphone"), selection: $preferences.recordMicrophoneDeviceID) {
                                Text(L10n.t("跟随系统默认", "System Default")).tag("")
                                ForEach(mics) { mic in
                                    Text(mic.name).tag(mic.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                        }
                    }
                }
                Divider()
                Toggle(L10n.t("默认显示鼠标移动轨迹", "Show mouse trail by default"), isOn: $preferences.recordShowMouseTrail)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("默认显示鼠标点击波纹", "Show click ripples by default"), isOn: $preferences.recordShowClickRipple)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("默认显示快捷键按键提示（仅组合键与功能键）", "Show keystroke HUD (shortcuts & function keys)"), isOn: $preferences.recordShowKeystrokes)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("默认开启摄像头圆形画中画", "Show circular webcam overlay by default"), isOn: $preferences.recordShowWebcam)
                    .font(AirType.rowTitle)
                Divider()
                Toggle(L10n.t("录制期间自动隐藏桌面图标（停录自动恢复）", "Hide desktop icons while recording (auto-restores)"), isOn: $preferences.recordHideDesktopIcons)
                    .font(AirType.rowTitle)
            }
            .settingsSearchTarget(.recording)
        }
    }
}
