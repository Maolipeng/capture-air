import AppKit
import CaptureAirCore
import SwiftUI

struct CaptureMenu: View {
    let controller: CaptureController

    var body: some View {
        if controller.isScrolling {
            Button(L10n.t("完成当前长截图", "Finish Scrolling Capture")) { controller.completeScrollFromMenu() }
            Button(L10n.t("取消当前长截图", "Cancel Scrolling Capture")) { controller.cancelScrollFromMenu() }
            Divider()
        }

        if controller.recording.isActive {
            Button(controller.recording.isPaused ? L10n.t("恢复录制", "Resume Recording") : L10n.t("暂停录制", "Pause Recording")) { controller.recording.togglePause() }
            if controller.recording.isMP4 {
                Button(controller.recording.isSystemAudioOn ? L10n.t("静音系统声音", "Mute System Audio") : L10n.t("开启系统声音", "Unmute System Audio")) {
                    controller.recording.toggleSystemAudio()
                }
                if #available(macOS 15.0, *) {
                    Button(controller.recording.isMicrophoneOn ? L10n.t("静音麦克风", "Mute Microphone") : L10n.t("开启麦克风", "Unmute Microphone")) {
                        controller.recording.toggleMicrophone()
                    }
                }
            }
            Button(controller.recording.isMouseTrailOn ? L10n.t("关闭鼠标轨迹", "Hide Mouse Trail") : L10n.t("开启鼠标轨迹", "Show Mouse Trail")) {
                controller.recording.toggleMouseTrail()
            }
            Button(L10n.t("添加步骤标记 (⌥⇧M)", "Add Step Marker (⌥⇧M)")) { controller.recording.addStepMarker() }
            Button(L10n.t("停止录制并交付", "Stop & Review Recording")) { controller.recording.stopAndDeliver() }
            Button(L10n.t("取消录制", "Cancel Recording")) { controller.recording.cancel() }
            Divider()
        }

        if let sec = controller.feedback.countdownSeconds {
            Button(L10n.t("取消延时截图（剩余 \(sec) 秒）", "Cancel Delayed Capture (\(sec)s left)")) { controller.cancelDelay() }
            Divider()
        }

        if !controller.feedback.pendingReceipts.isEmpty {
            Button(L10n.t("待保存截图…", "Pending Screenshot Saves…")) { controller.feedback.showPendingReceipts() }
            Divider()
        }

        if controller.isWhiteboardActive {
            Button(controller.whiteboard.state.isClickThrough ? L10n.t("画板：恢复绘制模式", "Whiteboard: Resume Drawing") : L10n.t("画板：切回桌面操作", "Whiteboard: Click-Through Desktop")) {
                controller.whiteboard.toggleClickThrough()
            }
            Button(L10n.t("退出演示画板", "Close Whiteboard")) { controller.toggleWhiteboard() }
            Divider()
        }

        if controller.isMirrorActive {
            Button(L10n.t("关闭实时镜像", "Stop Live Mirror")) { controller.stopMirror() }
            Divider()
        }

        if controller.desktopIcons.isHiddenByApp {
            Button(L10n.t("● 桌面图标已隐藏（点击立即恢复）", "● Desktop Icons Hidden (Click to Restore)")) {
                controller.desktopIcons.toggleManualHide()
            }
            Divider()
        }

        if let kit = controller.activeProjectKit {
            Button(L10n.t("● 正在采集：\(kit.name)（\(kit.itemCount) 项）", "● Collecting: \(kit.name) (\(kit.itemCount) items)")) {
                controller.openLibrary(tab: .projectKits)
            }
            Button(L10n.t("暂停 / 结束本次物料采集", "Stop Collecting to Kit")) {
                controller.activateProjectKit(nil)
            }
            Divider()
        }

        Group {
            ForEach([ShortcutAction.region, .window, .scrolling, .silentOCR], id: \.self) { action in
                Button(controller.shortcuts.unavailable.contains(action) ? action.title :
                    "\(action.title)    \(controller.shortcuts.hint(for: action))"
                ) {
                    controller.handleShortcut(action)
                }
            }
            Button(L10n.t("重用上次选区    \(controller.shortcuts.hint(for: .reuseLastSelection))", "Reuse Last Area    \(controller.shortcuts.hint(for: .reuseLastSelection))")) { controller.startReuseLastSelection() }
                .disabled(!controller.canReuseLastSelection())
            SavedCaptureRegionsMenu(controller: controller)

            Menu(L10n.t("全屏与延时截图", "Full Screen & Delayed")) {
                Button(L10n.t("立即全屏截图", "Capture Full Screen")) { controller.start(.fullScreen) }
                Divider()
                Button(L10n.t("3 秒后 · 区域截图", "Area in 3s")) { controller.startDelayed(.region, seconds: 3) }
                Button(L10n.t("5 秒后 · 区域截图", "Area in 5s")) { controller.startDelayed(.region, seconds: 5) }
                Divider()
                Button(L10n.t("3 秒后 · 窗口截图", "Window in 3s")) { controller.startDelayed(.window, seconds: 3) }
                Button(L10n.t("5 秒后 · 全屏截图", "Full Screen in 5s")) { controller.startDelayed(.fullScreen, seconds: 5) }
            }
        }
        .disabled(controller.isCapturing || controller.recording.isActive)

        Divider()

        Menu(L10n.t("屏幕录制与 GIF", "Screen Recording & GIF")) {
            Button(L10n.t("区域录屏 (MP4)…", "Record Area (MP4)…")) { controller.start(.recordRegion) }
            Button(L10n.t("录制指定窗口 (MP4)…", "Record Window (MP4)…")) { controller.start(.recordWindow) }
            Button(L10n.t("全屏录屏 (MP4)…", "Record Full Screen (MP4)…")) { controller.start(.recordFullScreen) }
            Button(L10n.t("录制上次选区 (MP4)…", "Record Last Area (MP4)…")) { controller.recordLastSelection(format: .mp4) }
                .disabled(!controller.canReuseLastSelection(forRecording: true))
            Divider()
            Button(L10n.t("录制区域 GIF 动图…", "Record Area (GIF)…")) { controller.start(.recordGIF) }
            Button(L10n.t("录制指定窗口 GIF…", "Record Window (GIF)…")) { controller.start(.recordWindowGIF) }
            Button(L10n.t("录制上次选区 (GIF)…", "Record Last Area (GIF)…")) { controller.recordLastSelection(format: .gif) }
                .disabled(!controller.canReuseLastSelection(forRecording: true))
        }
        .disabled(controller.isCapturing || controller.recording.isActive)

        if !AppEdition.isLite {
            Button(L10n.t("剪贴板悬浮窗    \(controller.shortcuts.hint(for: .clipboardPanel))", "Clipboard Panel    \(controller.shortcuts.hint(for: .clipboardPanel))")) {
                controller.toggleClipboardFloatingPanel()
            }
            Button(L10n.t("剪贴板图片一键贴图    \(controller.shortcuts.hint(for: .pinClipboard))", "Pin Image from Clipboard    \(controller.shortcuts.hint(for: .pinClipboard))")) {
                controller.pinImageFromClipboard()
            }
        }

        Divider()

        if AppEdition.isLite {
            Button(L10n.t("打开图片编辑…", "Open Image in Editor…")) { controller.openImageFile() }
            Button(L10n.t("快捷翻译…", "Quick Translate…")) { controller.openQuickTranslate() }
        } else {
            Menu(L10n.t("效率工具与演示", "Tools & Presentation")) {
                Button(L10n.t("打开图片编辑…", "Open Image in Editor…")) { controller.openImageFile() }
                Button(L10n.t("快捷翻译…", "Quick Translate…")) { controller.openQuickTranslate() }
                Divider()
                Button(L10n.t("屏幕取色", "Color Picker")) { controller.start(.colorPicker) }
                    .disabled(controller.isCapturing || controller.recording.isActive)
                Button(L10n.t("像素测量", "Pixel Ruler")) { controller.start(.measure) }
                    .disabled(controller.isCapturing || controller.recording.isActive)
                Divider()
                Button(controller.isWhiteboardActive ? L10n.t("退出演示画板", "Close Whiteboard") : L10n.t("开启屏幕画板    \(controller.shortcuts.hint(for: .whiteboard))", "Screen Whiteboard    \(controller.shortcuts.hint(for: .whiteboard))")) {
                    controller.toggleWhiteboard()
                }
                Button(controller.desktopIcons.isHiddenByApp ? L10n.t("恢复显示桌面图标", "Show Desktop Icons") : L10n.t("临时隐藏桌面图标（清洁桌面）", "Hide Desktop Icons")) {
                    controller.desktopIcons.toggleManualHide()
                }
                Button(L10n.t("实时区域镜像…", "Live Area Mirror…")) { controller.start(.mirrorRegion) }
                    .disabled(controller.isCapturing || controller.recording.isActive || controller.isMirrorActive)
                Button(L10n.t("实时窗口镜像…", "Live Window Mirror…")) { controller.start(.mirrorWindow) }
                    .disabled(controller.isCapturing || controller.recording.isActive || controller.isMirrorActive)
                Divider()
                Button(L10n.t("AI 助手面板…", "AI Assistant…")) { controller.openAIPanel() }
                Button(L10n.t("超级动作编排…", "Super Actions…")) { controller.openSuperActions() }
            }

            Menu(L10n.t("项目物料集", "Project Kits")) {
                Button(L10n.t("新建并开始采集…", "New Kit & Start Collecting…")) { controller.promptCreateProjectKit() }
                Button(L10n.t("打开项目物料集工作台…", "Open Project Kits…")) { controller.openLibrary(tab: .projectKits) }
                if controller.activeProjectKit != nil {
                    Button(L10n.t("暂停 / 结束当前采集", "Stop Collecting")) { controller.activateProjectKit(nil) }
                }
                if !controller.recentProjectKits.isEmpty {
                    Divider()
                    ForEach(controller.recentProjectKits.prefix(8)) { kit in
                        let isActive = controller.activeProjectKit?.id == kit.id
                        Button(isActive
                            ? L10n.t("✓ \(kit.name)（\(kit.itemCount) 项 · 采集中）", "✓ \(kit.name) (\(kit.itemCount) · Active)")
                            : L10n.t("\(kit.name)（\(kit.itemCount) 项）", "\(kit.name) (\(kit.itemCount))")
                        ) {
                            controller.activateProjectKit(isActive ? nil : kit.id)
                        }
                    }
                }
            }

            Menu(L10n.t("资料库与置顶贴图", "Library & Pins")) {
                Button(L10n.t("资料库与历史…", "Library & History…")) { controller.openLibrary(tab: .history) }
                    .keyboardShortcut("l", modifiers: .command)
                Button(L10n.t("剪贴板历史…", "Clipboard History…")) { controller.openLibrary(tab: .clipboard) }
                Button(L10n.t("晾衣架…", "Stash…")) { controller.openLibrary(tab: .stash) }
                Button(L10n.t("存证与核验…", "Evidence & Verification…")) { controller.openLibrary(tab: .evidence) }
                Divider()
                Button(L10n.t("显示全部置顶贴图 (\(controller.pins.pinCount))", "Show All Pins (\(controller.pins.pinCount))")) { controller.pins.showAll() }
                    .disabled(controller.pins.pinCount == 0)
                if controller.pins.ghostCount > 0 {
                    Button(L10n.t("恢复鼠标穿透贴图 (\(controller.pins.ghostCount))", "Restore Ghost Pins (\(controller.pins.ghostCount))")) { controller.pins.restoreAllGhostPins() }
                }
                Button(L10n.t("关闭全部置顶贴图", "Close All Pins")) { controller.pins.closeAll() }
                    .disabled(controller.pins.pinCount == 0)
            }
        }

        Divider()

        if !AppEdition.isLite {
            Button(L10n.t("编辑草稿…", "Editor Drafts…")) { controller.openEditorDrafts() }
        }
        Button(L10n.t("设置…", "Settings…")) { controller.showSettings() }
            .keyboardShortcut(",", modifiers: .command)
        Menu(L10n.t("上手引导与权限", "Guide & Permissions")) {
            Button(L10n.t("新手上手指南…", "Quick Start Guide…")) { controller.showOnboarding() }
            Button(L10n.t("屏幕录制权限…", "Screen Recording Permission…")) { controller.openPermissionSettings() }
        }

        Divider()

        Button(L10n.t("退出\(AppEdition.appName)", "Quit \(AppEdition.appName)")) { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}
