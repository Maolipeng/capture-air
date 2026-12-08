import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?

    func present(
        shortcuts: Shortcuts,
        onOpenPermissions: @escaping () -> Void,
        onStartFirstCapture: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        let root = OnboardingView(
            captureHint: shortcuts.hint(for: .region),
            reuseHint: shortcuts.hint(for: .reuseLastSelection),
            onOpenPermissions: onOpenPermissions,
            onStartFirstCapture: { [weak self] in
                self?.close()
                onDismiss()
                onStartFirstCapture()
            },
            onLater: { [weak self] in
                self?.close()
                onDismiss()
            }
        )
        if let existing = window {
            existing.contentViewController = NSHostingController(rootView: root)
            AirTheme.presentWindow(existing, level: AirTheme.WindowPriority.popup)
            return
        }
        let win = NSWindow(contentViewController: NSHostingController(rootView: root))
        win.title = "欢迎使用拾屏"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.popup)
        win.center()
        window = win
        AirTheme.presentWindow(win, level: AirTheme.WindowPriority.popup)
    }

    func close() {
        window?.orderOut(nil)
    }
}

private struct OnboardingView: View {
    let captureHint: String
    let reuseHint: String
    let onOpenPermissions: () -> Void
    let onStartFirstCapture: () -> Void
    let onLater: () -> Void

    @State private var hasScreenPermission = CGPreflightScreenCaptureAccess()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.08, green: 0.44, blue: 0.94), Color(red: 0.24, green: 0.66, blue: 1.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 48, height: 48)
                    Image(systemName: "viewfinder")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("拾屏已就绪，常驻顶部菜单栏")
                        .font(.system(size: 17, weight: .bold))
                    Text("不占用程序坞空间，三步完成首次截屏体验")
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 10) {
                stepRow(
                    number: "1",
                    title: "在屏幕右上角菜单栏找到拾屏",
                    detail: "点击顶部菜单栏中的「取景框」图标可随时呼出全部截图、长图、录屏、贴图与项目物料集。"
                )

                HStack(alignment: .top, spacing: 12) {
                    stepBadge("2")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("确认「屏幕录制」权限")
                                .font(AirType.rowTitle)
                            Text(hasScreenPermission ? "已授权" : "待授权")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(hasScreenPermission ? Color.green : AirTheme.adaptiveAmber)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    (hasScreenPermission ? Color.green : Color.orange).opacity(0.14),
                                    in: Capsule()
                                )
                        }
                        Text("仅在本地用于抓取屏幕与录屏，默认零联网、零上传。")
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if !hasScreenPermission {
                        Button("前往授权") {
                            _ = CGRequestScreenCaptureAccess()
                            onOpenPermissions()
                            hasScreenPermission = CGPreflightScreenCaptureAccess()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(AirTheme.cardFill(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(AirTheme.cardBorder(scheme), lineWidth: 1)
                )

                stepRow(
                    number: "3",
                    title: "按下 \(captureHint) 截第一张图（回车即复制）",
                    detail: "选区阶段按空格可快切窗口，方向键逐像素微调；双击文字可直接改字；按 \(reuseHint) 可重用上次选区。"
                )
            }

            HStack {
                Button("稍后自己探索", action: onLater)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .font(AirType.control)
                Spacer()
                AirPrimaryCTA(title: "立即截第一张图 (\(captureHint))", icon: "viewfinder", height: 34) {
                    onStartFirstCapture()
                }
            }
        }
        .padding(22)
        .frame(width: 492)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasScreenPermission = CGPreflightScreenCaptureAccess()
        }
    }

    private func stepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            stepBadge(number)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(AirType.rowTitle)
                Text(detail)
                    .font(AirType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(AirTheme.cardFill(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(AirTheme.cardBorder(scheme), lineWidth: 1)
        )
    }

    private func stepBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .foregroundStyle(AirTheme.selectedPillInk(scheme))
            .frame(width: 22, height: 22)
            .background(AirTheme.selectedPillFill(scheme), in: Circle())
    }
}
