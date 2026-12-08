import CaptureAirCore
import CoreGraphics
import Foundation
import Observation

@MainActor
@Observable
final class RecordingStepPreviews {
    private(set) var images: [UUID: CGImage] = [:]
    private(set) var unavailable: Set<UUID> = []
    @ObservationIgnored var currentTime: ((UUID) -> Double?)?
    @ObservationIgnored private var requestedTimes: [UUID: Double] = [:]
    @ObservationIgnored private var completedTimes: [UUID: Double] = [:]
    @ObservationIgnored private var pending: [StepMarker] = []
    @ObservationIgnored private var loadingTask: Task<Void, Never>?
    private let sourceURL: URL

    init(sourceURL: URL) { self.sourceURL = sourceURL }

    func request(for marker: StepMarker) {
        let time = marker.effectiveTimeSeconds
        guard requestedTimes[marker.id] != time, completedTimes[marker.id] != time else { return }
        requestedTimes[marker.id] = time
        pending.removeAll { $0.id == marker.id }
        pending.append(marker)
        unavailable.remove(marker.id)
        guard loadingTask == nil else { return }

        loadingTask = Task { [weak self, sourceURL] in
            while !Task.isCancelled, let next = self?.popNext() {
                let time = next.effectiveTimeSeconds
                let image = try? await MediaExporter.extractCrispFrame(
                    from: sourceURL, around: time, maximumSize: CGSize(width: 360, height: 224)
                )
                guard !Task.isCancelled else { return }
                self?.publish(image, for: next, time: time)
            }
            guard !Task.isCancelled else { return }
            self?.loadingTask = nil
        }
    }

    func remove(id: UUID) {
        images.removeValue(forKey: id)
        unavailable.remove(id)
        pending.removeAll { $0.id == id }
        requestedTimes.removeValue(forKey: id)
        completedTimes.removeValue(forKey: id)
    }

    func cancel() {
        loadingTask?.cancel()
        loadingTask = nil
        pending.removeAll()
        requestedTimes.removeAll()
        completedTimes.removeAll()
        images.removeAll()
        unavailable.removeAll()
    }

    private func popNext() -> StepMarker? {
        guard !pending.isEmpty else { return nil }
        return pending.removeFirst()
    }

    private func publish(_ image: CGImage?, for marker: StepMarker, time: Double) {
        guard requestedTimes[marker.id] == time else { return }
        requestedTimes.removeValue(forKey: marker.id)
        guard currentTime?(marker.id) == time else { return }
        completedTimes[marker.id] = time
        images[marker.id] = image
        if image == nil { unavailable.insert(marker.id) }
    }
}
