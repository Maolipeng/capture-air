import AppKit
import CaptureAirCore
import SwiftUI

struct SavedCaptureRegion: Codable, Identifiable {
    let id: UUID
    var name: String
    let displayKey: String
    let rect: CGRect

    func fits(in displaySize: CGSize) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.width >= 6 && rect.height >= 6
            && CGRect(origin: .zero, size: displaySize).contains(rect)
    }
}

struct SavedCaptureRegionsMenu: View {
    let controller: CaptureController

    var body: some View {
        Menu(L10n.t("常用选区", "Saved Capture Areas")) {
            ForEach(controller.preferences.savedCaptureRegions) { region in
                Button(region.name) { controller.captureSavedRegion(region) }
            }
            if !controller.preferences.savedCaptureRegions.isEmpty { Divider() }
            Button(L10n.t("将上次选区存为常用…", "Save Last Area…")) { controller.saveLastCaptureRegion() }
                .disabled(!controller.canReuseLastSelection())
            if !controller.preferences.savedCaptureRegions.isEmpty {
                Menu(L10n.t("管理常用选区", "Manage Saved Areas")) {
                    ForEach(controller.preferences.savedCaptureRegions) { region in
                        Menu(region.name) {
                            Button(L10n.t("重命名…", "Rename…")) { controller.renameCaptureRegion(region) }
                            Button(L10n.t("删除", "Delete"), role: .destructive) { controller.removeCaptureRegion(region) }
                        }
                    }
                }
            }
        }
    }
}

extension CaptureController {
    func captureSavedRegion(_ region: SavedCaptureRegion) {
        guard let screen = NSScreen.screens.first(where: { displayKey(for: $0) == region.displayKey }) else {
            showToast(L10n.t("请连接用于保存此选区的显示器。", "Connect the display used to save this area."))
            return
        }
        guard region.fits(in: screen.frame.size) else {
            showToast(L10n.t("显示尺寸已变化，常用选区超出当前范围。", "The display size changed and this area no longer fits."))
            return
        }
        start(.region, initialSelection: region.rect, preferredScreen: screen)
    }

    func saveLastCaptureRegion() {
        guard let display = NSScreen.captureMouseScreen, let key = displayKey(for: display),
              let rect = preferences.lastSelection(for: key) else { return }
        let region = SavedCaptureRegion(id: UUID(), name: "", displayKey: key, rect: rect)
        guard region.fits(in: display.frame.size),
              let name = captureRegionName(L10n.t("保存常用选区", "Save Capture Area"),
                                           details: L10n.t("记录此显示器上的 \(Int(rect.width)) × \(Int(rect.height)) 点选区。",
                                                           "Save the \(Int(rect.width)) × \(Int(rect.height)) pt area on this display.")) else { return }
        var named = region
        named.name = name
        preferences.savedCaptureRegions.append(named)
    }

    func renameCaptureRegion(_ region: SavedCaptureRegion) {
        guard let name = captureRegionName(L10n.t("重命名常用选区", "Rename Capture Area"),
                                           existing: region),
              let index = preferences.savedCaptureRegions.firstIndex(where: { $0.id == region.id }) else { return }
        preferences.savedCaptureRegions[index].name = name
    }

    func removeCaptureRegion(_ region: SavedCaptureRegion) {
        let alert = NSAlert()
        alert.messageText = L10n.t("删除常用选区「\(region.name)」？", "Delete saved area “\(region.name)”?")
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        alert.addButton(withTitle: L10n.t("删除", "Delete"))
        guard AirTheme.runAlert(alert) == .alertSecondButtonReturn else { return }
        preferences.savedCaptureRegions.removeAll { $0.id == region.id }
    }

    private func captureRegionName(_ title: String, details: String = "", existing: SavedCaptureRegion? = nil) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        let field = NSTextField(string: existing?.name ?? "")
        field.placeholderString = L10n.t("例如：浏览器内容区", "For example: Browser Content")
        field.frame = CGRect(x: 0, y: 0, width: 250, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: L10n.t("保存", "Save"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        guard AirTheme.runAlert(alert) == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showToast(L10n.t("请输入选区名称。", "Enter a name for the area."))
            return nil
        }
        guard !preferences.savedCaptureRegions.contains(where: {
            $0.id != existing?.id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else {
            showToast(L10n.t("已有同名常用选区。", "An area with that name already exists."))
            return nil
        }
        return name
    }
}
