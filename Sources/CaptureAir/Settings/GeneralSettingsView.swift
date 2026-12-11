import AppKit
import CaptureAirCore
import SwiftUI

struct GeneralSettingsView: View {
    @Bindable var preferences: AppPreferences
    let initialLanguage: AppLanguage

    var body: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("外观、语言与启动", "Appearance, Language & Startup"), icon: "paintbrush") {
                SettingsRow(L10n.t("应用外观", "Appearance")) {
                    Picker(L10n.t("应用外观", "Appearance"), selection: $preferences.appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    SettingsRow(L10n.t("界面材质", "Surface Material")) {
                        Picker(L10n.t("界面材质", "Surface Material"), selection: $preferences.surfaceStyle) {
                            ForEach(AirGlassRuntime.isSystemSupported ? VisualSurfaceStyle.allCases : [.auto, .classic]) {
                                Text($0.title).tag($0)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 240)
                    }
                    SurfaceMaterialPreviewStrip()
                    Text(AirGlassRuntime.shared.statusSummary)
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                Divider()
                SettingsRow(L10n.t("界面语言", "Language")) {
                    Picker(L10n.t("界面语言", "Language"), selection: $preferences.appLanguage) {
                        ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }
                if preferences.appLanguage != initialLanguage {
                    HStack(spacing: 8) {
                        Text(L10n.t("切换语言后重启应用即可完全生效。", "Relaunch to apply the new language everywhere."))
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.t("立即重启生效", "Relaunch Now")) {
                            relaunchApp()
                        }
                        .controlSize(.small)
                    }
                }
                Divider()
                Toggle(L10n.t("登录 macOS 时自动启动拾屏", "Launch Capture Air at login"), isOn: $preferences.launchAtLogin)
                    .font(AirType.rowTitle)
                if let err = preferences.loginItemError {
                    Text(err).font(AirType.caption).foregroundStyle(AirTheme.adaptiveAmber)
                }
                Divider()
                Toggle(L10n.t("截图完成后显示角落快捷拖拽浮窗", "Show corner quick-drag overlay after capture"), isOn: $preferences.quickOverlayEnabled)
                    .font(AirType.rowTitle)
                if preferences.quickOverlayEnabled {
                    SettingsRow(L10n.t("浮窗停留时间", "Overlay Stay Duration")) {
                        Picker(L10n.t("浮窗停留时间", "Overlay Stay Duration"), selection: $preferences.quickOverlayDuration) {
                            ForEach(QuickOverlayDuration.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 280)
                    }
                }
                Divider()
                Toggle(L10n.t("复制图片或保存后关闭编辑器", "Close editor after copying or saving an image"), isOn: $preferences.closeEditorAfterCopyOrSave)
                    .font(AirType.rowTitle)
            }

            AirInspectorSection(title: L10n.t("屏幕取色偏好", "Color Picker"), icon: "eyedropper") {
                SettingsRow(L10n.t("默认复制颜色格式", "Default Copy Format")) {
                    Picker(L10n.t("默认复制颜色格式", "Default Copy Format"), selection: $preferences.colorFormat) {
                        ForEach(ColorCopyFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
            }
        }
    }

    private func relaunchApp() {
        let url = Bundle.main.bundleURL
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}

private struct SurfaceMaterialPreviewStrip: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let useGlass = AirGlassRuntime.shared.isLiquidGlassActive
        let barShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let pillShape = RoundedRectangle(cornerRadius: 7.5, style: .continuous)
        ZStack {
            LinearGradient(
                colors: scheme == .dark
                    ? [Color(red: 0.10, green: 0.24, blue: 0.48), Color(red: 0.28, green: 0.14, blue: 0.46), Color(red: 0.08, green: 0.34, blue: 0.42)]
                    : [Color(red: 0.42, green: 0.72, blue: 1.0), Color(red: 0.68, green: 0.56, blue: 0.98), Color(red: 0.38, green: 0.84, blue: 0.78)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color.white.opacity(scheme == .dark ? 0.22 : 0.48))
                .frame(width: 58, height: 58)
                .offset(x: -76, y: -12)
            Circle()
                .fill(Color.cyan.opacity(scheme == .dark ? 0.32 : 0.45))
                .frame(width: 66, height: 66)
                .offset(x: 82, y: 14)

            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 11, weight: .semibold))
                    Text(L10n.t("截图", "Area"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(AirTheme.activePillInk(scheme))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background {
                    pillShape
                        .fill(AirTheme.activePillFill(scheme))
                        .overlay {
                            if useGlass {
                                pillShape.strokeBorder(AirTheme.glassSelectedBorder(scheme), lineWidth: 0.8)
                            }
                        }
                }

                HStack(spacing: 4) {
                    Image(systemName: "scroll")
                        .font(.system(size: 11, weight: .medium))
                    Text(L10n.t("长图", "Scroll"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                .padding(.horizontal, 8)
                .frame(height: 24)

                HStack(spacing: 4) {
                    Image(systemName: "record.circle")
                        .font(.system(size: 11, weight: .medium))
                    Text(L10n.t("录屏", "Video"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(AirTheme.floatingAdaptiveInk(scheme))
                .padding(.horizontal, 8)
                .frame(height: 24)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .airGlassSurface(in: barShape, variant: .regular, interactive: false, includeBehindWindowBacking: false, shadowRadius: 8, shadowY: 3)
        }
        .frame(height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .animation(AirTheme.quickSpring, value: useGlass)
    }
}
