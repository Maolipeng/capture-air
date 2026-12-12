import SwiftUI

extension View {
    func airWorkspace() -> some View {
        modifier(AirWorkspaceBackground())
    }

    func airWorkspaceRail(backing: Color = .clear) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return background(backing, in: shape)
            .airGlassSurface(in: shape, includeBehindWindowBacking: false, shadowRadius: 9, shadowY: 3)
    }

    func airWorkspaceCard(cornerRadius: CGFloat = 12) -> some View {
        modifier(AirWorkspacePanel(cornerRadius: cornerRadius, inset: false))
    }

    func airWorkspaceWell(cornerRadius: CGFloat = 8) -> some View {
        modifier(AirWorkspacePanel(cornerRadius: cornerRadius, inset: true))
    }
}

private struct AirWorkspaceBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .tint(AirTheme.controlTint)
            .background {
                ZStack {
                    Color(nsColor: AirTheme.workspaceBackground)
                    if AirGlassRuntime.shared.isLiquidGlassActive {
                        RadialGradient(
                            colors: [AirTheme.glacialBlue.opacity(scheme == .dark ? 0.09 : 0.10), .clear],
                            center: .topLeading, startRadius: 20, endRadius: 660
                        )
                    }
                }
                .allowsHitTesting(false)
            }
    }
}

private struct AirWorkspacePanel: ViewModifier {
    let cornerRadius: CGFloat
    let inset: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let glass = AirGlassRuntime.shared.isLiquidGlassActive
        return content
            .background {
                shape
                    .fill(inset ? AirTheme.trayFill(scheme) : AirTheme.cardFill(scheme))
                    .shadow(color: .black.opacity(inset ? 0 : (scheme == .dark ? 0.26 : 0.06)),
                            radius: 4, y: 2)
            }
            .overlay {
                shape.strokeBorder(AirTheme.cardBorder(scheme), lineWidth: 0.75)
                    .overlay {
                        if glass {
                            shape.strokeBorder(AirTheme.glassRim(scheme), lineWidth: 0.85)
                        }
                    }
                    .allowsHitTesting(false)
            }
    }
}

struct AirWorkspaceIcon: View {
    let symbol: String
    var size: CGFloat = 22
    var color: Color = AirTheme.glacialBlue

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.51, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .airWorkspaceWell(cornerRadius: size * 0.27)
            .accessibilityHidden(true)
    }
}

/// A shared label for navigation in the settings and library rails.
struct AirWorkspaceNavigationLabel<Trailing: View>: View {
    let title: String
    let symbol: String
    let active: Bool
    let selection: Namespace.ID
    @ViewBuilder let trailing: Trailing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(title)
                .font(AirType.rowTitle.weight(active ? .semibold : .medium))
                .foregroundStyle(Color.primary.opacity(active ? 1 : 0.76))
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 33)
        .airSelectionLens(active: active, in: shape, scheme: scheme,
                          fallback: AirTheme.trayFill(scheme), namespace: selection)
        .contentShape(shape)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
