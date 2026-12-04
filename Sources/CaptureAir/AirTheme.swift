import AppKit
import CaptureAirCore
import SwiftUI

/// Capture Air native macOS visual language:
/// Glacial alpine blue accents, native vibrancy materials, subtle specular hairlines,
/// and responsive hover/press micro-interactions across Light and Dark appearances.
enum AirTheme {
    // Signature glacial blue accent from DESIGN.md & prototype.css
    static let glacialBlue = Color(red: 0.37, green: 0.65, blue: 1.0)
    static let iceAction = Color(red: 0.55, green: 0.76, blue: 1.0)
    static let iceActionHover = Color(red: 0.67, green: 0.84, blue: 1.0)
    static let iceActionInk = Color(red: 0.06, green: 0.14, blue: 0.24)
    static let deepHudFill = NSColor(srgbRed: 0.08, green: 0.12, blue: 0.19, alpha: 0.92)
    static let selectionBlue = NSColor(srgbRed: 0.37, green: 0.65, blue: 1.0, alpha: 1.0)

    static let quickSpring = Animation.spring(response: 0.22, dampingFraction: 0.82)
    static let gentleEase = Animation.easeOut(duration: 0.16)

    static func gradient(for preset: BackgroundPreset) -> LinearGradient {
        let colors = preset.gradientColors.map { Color(cgColor: $0) }
        if colors.isEmpty {
            return LinearGradient(colors: [Color.primary.opacity(0.06), Color.primary.opacity(0.14)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        if colors.count == 1 {
            return LinearGradient(colors: [colors[0], colors[0]], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    @MainActor
    static func styleWindow(_ window: NSWindow, unifiedToolbar: Bool = false) {
        window.titlebarAppearsTransparent = unifiedToolbar
        window.isMovableByWindowBackground = false
        window.backgroundColor = .windowBackgroundColor
        if unifiedToolbar {
            window.toolbarStyle = .unified
        }
    }
}

/// Tactile macOS icon button with smooth hover tint, press micro-scale, and selected pill state.
struct AirIconButton: View {
    let icon: String
    let title: String
    var isSelected: Bool = false
    var isDisabled: Bool = false
    var size: CGSize = CGSize(width: 30, height: 30)
    var tint: Color = AirTheme.glacialBlue
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: size.width, height: size.height)
                .background(backgroundShape)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(tint.opacity(0.45), lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(AirPressButtonStyle())
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.36 : 1)
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) { isHovered = hovering }
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var foregroundColor: Color {
        if isSelected { return tint }
        return isHovered ? .primary : .primary.opacity(0.84)
    }

    @ViewBuilder
    private var backgroundShape: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(0.18))
        } else if isHovered && !isDisabled {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.08))
        } else {
            Color.clear
        }
    }
}

/// Signature Capture Air primary CTA button (crisp ice-blue on dark, rich azure on light).
struct AirPrimaryCTA: View {
    let title: String
    var icon: String? = nil
    var height: CGFloat = 30
    var compact: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(scheme == .dark ? AirTheme.iceActionInk : .white)
            .padding(.horizontal, compact ? 10 : 13)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(fillColor)
                    .shadow(color: AirTheme.glacialBlue.opacity(isHovered ? 0.35 : 0.20), radius: isHovered ? 6 : 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(Color.white.opacity(scheme == .dark ? 0.35 : 0.22), lineWidth: 0.75)
            )
        }
        .buttonStyle(AirPressButtonStyle())
        .onHover { hovering in
            withAnimation(AirTheme.gentleEase) { isHovered = hovering }
        }
    }

    private var fillColor: Color {
        if scheme == .dark {
            return isHovered ? AirTheme.iceActionHover : AirTheme.iceAction
        } else {
            return isHovered ? Color(red: 0.14, green: 0.44, blue: 0.92) : Color(red: 0.18, green: 0.50, blue: 0.96)
        }
    }
}

struct AirPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(AirTheme.quickSpring, value: configuration.isPressed)
    }
}

/// Refined frosted floating container with specular hairline edge and layered ambient shadow.
struct AirFloatingChrome<Content: View>: View {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 10
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .padding(padding)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(scheme == .dark ? 0.22 : 0.72),
                                Color.primary.opacity(scheme == .dark ? 0.08 : 0.10)
                            ],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.42 : 0.16), radius: 18, y: 8)
    }
}

/// Clean inspector section replacing nested GroupBoxes with airy macOS studio rhythm.
struct AirInspectorSection<Content: View>: View {
    let title: String
    var icon: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AirTheme.glacialBlue)
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }
}

/// Interactive visual color dot palette (replaces plain text color menus).
struct AirColorSwatchGrid: View {
    let selected: AnnotationColor
    let onSelect: (AnnotationColor) -> Void

    var body: some View {
        HStack(spacing: 7) {
            ForEach(AnnotationColor.allCases) { color in
                let active = selected == color
                Button {
                    onSelect(color)
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: color.nsColor))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(color == .white ? 0.25 : 0.12), lineWidth: 1))
                        if active {
                            Circle()
                                .strokeBorder(AirTheme.glacialBlue, lineWidth: 2)
                                .frame(width: 24, height: 24)
                        }
                    }
                    .frame(width: 24, height: 24)
                }
                .buttonStyle(AirPressButtonStyle())
                .help(color.title)
            }
        }
    }
}

/// Keyboard shortcut keycap badge (e.g. ⌥⇧A) styled for macOS Settings.
struct AirKeycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
            )
    }
}

/// Pulsing live indicator dot for active recording / mirror sessions.
struct AirLiveDot: View {
    let color: Color
    var pulsing: Bool = true
    @State private var pulse = false

    var body: some View {
        ZStack {
            if pulsing {
                Circle()
                    .fill(color.opacity(0.38))
                    .frame(width: 14, height: 14)
                    .scaleEffect(pulse ? 1.35 : 0.75)
                    .opacity(pulse ? 0 : 0.8)
            }
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
        .frame(width: 14, height: 14)
        .onAppear {
            guard pulsing else { return }
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}
