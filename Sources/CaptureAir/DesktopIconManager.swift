import AppKit
import CaptureAirCore
import Foundation
import Observation

/// Manages clean-desktop mode (temporarily hiding macOS Finder desktop icons during recording
/// or manual presentation toggle) with crash-safe persistence so icons are ALWAYS restored.
@MainActor
@Observable
final class DesktopIconManager {
    private static let stateDefaultsKey = "captureAirDesktopIconHideStateV1"
    private static let finderBundleID = "com.apple.finder" as CFString
    private static let createDesktopKey = "CreateDesktop" as CFString

    private(set) var isHiddenByApp = false
    private var recordingHideActive = false
    private var manualHideActive = false
    private var state: DesktopIconHideState

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.stateDefaultsKey),
           let decoded = try? JSONDecoder().decode(DesktopIconHideState.self, from: data) {
            self.state = decoded
        } else {
            self.state = DesktopIconHideState()
        }
        self.isHiddenByApp = state.hiddenByApp
    }

    /// Called on app launch: if a previous run terminated unexpectedly while desktop icons were hidden,
    /// restore Finder's original state immediately.
    func restoreIfLeftHiddenFromPreviousRun() {
        guard state.hiddenByApp else { return }
        applyRestore()
    }

    func beginRecordingHide() {
        recordingHideActive = true
        syncDesiredHideState()
    }

    func endRecordingHide() {
        recordingHideActive = false
        syncDesiredHideState()
    }

    func toggleManualHide() {
        manualHideActive.toggle()
        syncDesiredHideState()
    }

    /// Called on app termination so we never leave the user's desktop icons hidden.
    func restoreImmediatelyOnTerminate() {
        recordingHideActive = false
        manualHideActive = false
        guard state.hiddenByApp else { return }
        let transition = state.requestingRestore()
        commit(transition, synchronous: true)
    }

    private func syncDesiredHideState() {
        let shouldHide = recordingHideActive || manualHideActive
        if shouldHide {
            let current = readCurrentFinderCreateDesktop()
            let transition = state.requestingHide(currentFinderCreateDesktop: current)
            commit(transition, synchronous: false)
        } else {
            applyRestore()
        }
    }

    private func applyRestore() {
        let transition = state.requestingRestore()
        commit(transition, synchronous: false)
    }

    private func commit(_ transition: DesktopIconHideState.Transition, synchronous: Bool) {
        state = transition.nextState
        isHiddenByApp = state.hiddenByApp
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.stateDefaultsKey)
        }
        guard transition.finderAction != .noOp else { return }

        switch transition.finderAction {
        case .noOp:
            return
        case .setCreateDesktop(let value):
            CFPreferencesSetAppValue(Self.createDesktopKey, value ? kCFBooleanTrue : kCFBooleanFalse, Self.finderBundleID)
        case .removeCreateDesktopOverride:
            CFPreferencesSetAppValue(Self.createDesktopKey, nil, Self.finderBundleID)
        }
        CFPreferencesAppSynchronize(Self.finderBundleID)
        reloadFinder(synchronous: synchronous)
    }

    private func readCurrentFinderCreateDesktop() -> Bool? {
        CFPreferencesAppSynchronize(Self.finderBundleID)
        guard let raw = CFPreferencesCopyAppValue(Self.createDesktopKey, Self.finderBundleID) else {
            return nil
        }
        if let num = raw as? NSNumber {
            return num.boolValue
        }
        if let str = raw as? String {
            return (str as NSString).boolValue
        }
        return nil
    }

    private func reloadFinder(synchronous: Bool) {
        if synchronous {
            Self.executeFinderReload(synchronous: true)
        } else {
            Task.detached(priority: .utility) {
                Self.executeFinderReload(synchronous: false)
            }
        }
    }

    nonisolated private static func executeFinderReload(synchronous: Bool) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["Finder"]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        try? task.run()
        if synchronous {
            task.waitUntilExit()
        }
    }
}
