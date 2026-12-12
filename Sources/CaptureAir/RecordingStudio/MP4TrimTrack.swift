import AppKit
import CaptureAirCore
import Foundation
import SwiftUI

struct MP4TrimTrack: View {
    let model: MP4StudioModel

    @State private var dragTarget: DragTarget?
    @FocusState private var focusedEdge: MP4StudioModel.TrimEdge?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let gripWidth: CGFloat = 17
    private let trackHeight: CGFloat = 22
    private var canTrim: Bool { model.duration >= 0.4 }

    private enum DragTarget {
        case edge(MP4StudioModel.TrimEdge, originalTime: Double)
        case playhead
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(L10n.t("起点 \(Self.timeLabel(model.trimStart))",
                            "Start \(Self.timeLabel(model.trimStart))"))
                Spacer()
                Text(Self.timeLabel(model.playheadTime))
                    .foregroundStyle(AirTheme.glacialBlue)
                    .accessibilityLabel(L10n.t("播放位置 \(Self.timeLabel(model.playheadTime))",
                                                "Playhead \(Self.timeLabel(model.playheadTime))"))
                Spacer()
                Text(L10n.t("终点 \(Self.timeLabel(model.trimEnd))",
                            "End \(Self.timeLabel(model.trimEnd))"))
            }
            .font(AirType.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            GeometryReader { geometry in
                let width = max(geometry.size.width - gripWidth * 2, 1)
                let start = offset(model.trimStart, width: width)
                let end = offset(model.trimEnd, width: width)

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(AirTheme.trayFill(scheme))
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(AirTheme.cardBorder(scheme), lineWidth: 1)
                        }
                        .frame(width: width, height: trackHeight)
                        .offset(x: gripWidth)

                    Rectangle()
                        .fill(AirTheme.glacialBlue.opacity(scheme == .dark ? 0.29 : 0.21))
                        .frame(width: end - start, height: trackHeight)
                        .offset(x: start)
                        .allowsHitTesting(false)

                    ForEach(model.cutRanges) { range in
                        let cutStart = offset(max(model.trimStart, range.startSeconds), width: width)
                        let cutEnd = offset(min(model.trimEnd, range.endSeconds), width: width)
                        if cutStart < cutEnd {
                            Rectangle()
                                .fill(Color.red.opacity(scheme == .dark ? 0.52 : 0.44))
                                .frame(width: cutEnd - cutStart, height: trackHeight)
                                .offset(x: cutStart)
                                .allowsHitTesting(false)
                        }
                    }

                    if let pending = model.pendingCutStart, (model.trimStart...model.trimEnd).contains(pending) {
                        Rectangle()
                            .fill(AirTheme.adaptiveAmber)
                            .frame(width: 2, height: trackHeight)
                            .offset(x: offset(pending, width: width) - 1)
                            .allowsHitTesting(false)
                    }

                    Capsule()
                        .fill(AirTheme.glacialBlue)
                        .frame(width: 2, height: trackHeight + 8)
                        .offset(x: offset(model.playheadTime, width: width) - 1)
                        .allowsHitTesting(false)

                    grip(.start, origin: start - gripWidth)
                    grip(.end, origin: end)

                    TrimTrackPointerInput(
                        onMove: { from, to in updateScrub(from: from, to: to, width: width, start: start, end: end) },
                        onEnd: { dragTarget = nil }
                    )
                    .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .frame(height: trackHeight + 12)
        }
    }

    static func timeLabel(_ seconds: Double) -> String {
        let centiseconds = Int((max(0, seconds) * 100).rounded())
        return String(format: "%02d:%02d.%02d", centiseconds / 6000, (centiseconds / 100) % 60, centiseconds % 100)
    }

    private func offset(_ seconds: Double, width: CGFloat) -> CGFloat {
        gripWidth + width * min(max(seconds / model.duration, 0), 1)
    }

    private func grip(_ edge: MP4StudioModel.TrimEdge, origin: CGFloat) -> some View {
        let start = edge == .start
        let active = focusedEdge == edge
        let title = start ? L10n.t("裁剪起点", "Trim Start") : L10n.t("裁剪终点", "Trim End")
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Image(systemName: "line.3.horizontal")
            .rotationEffect(.degrees(90))
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(active ? AirTheme.glacialBlue : .primary)
            .frame(width: gripWidth, height: trackHeight + 8)
            .airGlassSurface(in: shape, variant: .regular, interactive: canTrim,
                             includeBehindWindowBacking: false, shadowRadius: active ? 4 : 2, shadowY: 1)
            .overlay {
                shape.strokeBorder(active ? AirTheme.glacialBlue.opacity(0.76) : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : AirTheme.gentleEase, value: active)
            .contentShape(Rectangle())
            .focusable(canTrim)
            .focused($focusedEdge, equals: edge)
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                guard canTrim else { return .ignored }
                let step = press.modifiers.contains(.shift) ? 1.0 : 0.1
                adjust(edge, by: press.key == .leftArrow ? -step : step)
                return .handled
            }
            .help(title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(Self.timeLabel(start ? model.trimStart : model.trimEnd))
            .accessibilityAdjustableAction { direction in
                guard canTrim else { return }
                switch direction {
                case .increment: adjust(edge, by: 0.1)
                case .decrement: adjust(edge, by: -0.1)
                @unknown default: break
                }
            }
            .offset(x: origin)
            .opacity(canTrim ? 1 : 0.5)
    }

    private func updateScrub(from origin: CGFloat, to position: CGFloat, width: CGFloat, start: CGFloat, end: CGFloat) {
        if dragTarget == nil {
            if canTrim && (start - gripWidth...start).contains(origin) {
                focusedEdge = .start
                dragTarget = .edge(.start, originalTime: model.trimStart)
            } else if canTrim && (end...end + gripWidth).contains(origin) {
                focusedEdge = .end
                dragTarget = .edge(.end, originalTime: model.trimEnd)
            } else {
                focusedEdge = nil
                dragTarget = .playhead
            }
        }

        switch dragTarget {
        case .edge(let edge, let originalTime):
            model.updateTrimEdge(edge, to: originalTime + (position - origin) / width * model.duration)
        case .playhead:
            model.seekTimeline(to: (position - gripWidth) / width * model.duration)
        case nil:
            break
        }
    }

    private func adjust(_ edge: MP4StudioModel.TrimEdge, by delta: Double) {
        let seconds = edge == .start ? model.trimStart : model.trimEnd
        model.updateTrimEdge(edge, to: seconds + delta)
    }
}

/// Keeps scrubbing scoped to the track while continuing to receive drags beyond its edges.
private struct TrimTrackPointerInput: NSViewRepresentable {
    let onMove: (CGFloat, CGFloat) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> TrackView { TrackView() }

    func updateNSView(_ view: TrackView, context: Context) {
        view.onMove = onMove
        view.onEnd = onEnd
    }

    final class TrackView: NSView {
        var onMove: ((CGFloat, CGFloat) -> Void)?
        var onEnd: (() -> Void)?
        private var origin: CGFloat?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            let position = convert(event.locationInWindow, from: nil).x
            origin = position
            onMove?(position, position)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            onMove?(origin, convert(event.locationInWindow, from: nil).x)
        }

        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            origin = nil
            onEnd?()
        }
    }
}
