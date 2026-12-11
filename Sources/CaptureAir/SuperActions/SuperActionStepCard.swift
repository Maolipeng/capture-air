import CaptureAirCore
import SwiftUI

struct SuperActionStepCard: View {
    let index: Int
    let totalCount: Int
    let step: SuperActionStepKind
    let inputType: SuperActionIOType
    let outputType: SuperActionIOType
    let errorMessage: String?
    let resultStatus: SuperActionStepResult.Status?
    let isExpanded: Bool
    let isDropTarget: Bool
    var availableShortcuts: [String] = []
    var isLoadingShortcuts: Bool = false
    var onRefreshShortcuts: () -> Void = {}
    let onToggleExpand: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRemove: () -> Void
    let onUpdateStep: (SuperActionStepKind) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(isHovered ? 0.85 : 0.55))
                    .help(L10n.t("按住拖动可调整步骤顺序", "Drag to reorder steps"))

                Text("\(index + 1)")
                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(errorMessage != nil ? AirTheme.adaptiveAmber : AirTheme.glacialBlue)
                    .frame(width: 26, height: 26)
                    .background(
                        (errorMessage != nil ? AirTheme.adaptiveAmber : AirTheme.glacialBlue).opacity(0.15),
                        in: Circle()
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(step.title)
                        .font(AirType.rowTitle)
                        .lineLimit(1)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(AirType.caption)
                            .foregroundStyle(AirTheme.adaptiveAmber)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { onToggleExpand() }

                Spacer(minLength: 6)

                if let resultStatus {
                    statusBadge(resultStatus)
                }

                if step.requiresExternalConfirmation {
                    Text(L10n.t("外部", "External"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AirTheme.adaptiveAmber)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AirTheme.adaptiveAmber.opacity(0.14), in: Capsule())
                        .help(L10n.t("此步骤将把内容交由外部应用、快捷指令或本机脚本处理", "This step passes data to an external app, Shortcut, or local script"))
                }

                Text("\(inputType.title) → \(outputType.title)")
                    .font(AirType.badge)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AirTheme.trayFill(scheme), in: Capsule())

                if step.isConfigurable {
                    AirIconButton(
                        icon: isExpanded ? "chevron.up" : "slider.horizontal.3",
                        title: isExpanded ? L10n.t("收起参数设置", "Collapse Options") : L10n.t("编辑步骤参数", "Edit Options"),
                        isSelected: isExpanded,
                        size: CGSize(width: 26, height: 26)
                    ) {
                        onToggleExpand()
                    }
                }

                AirIconButton(
                    icon: "arrow.up",
                    title: L10n.t("上移一步", "Move Up"),
                    isDisabled: index == 0,
                    size: CGSize(width: 24, height: 24)
                ) {
                    onMoveUp()
                }

                AirIconButton(
                    icon: "arrow.down",
                    title: L10n.t("下移一步", "Move Down"),
                    isDisabled: index + 1 >= totalCount,
                    size: CGSize(width: 24, height: 24)
                ) {
                    onMoveDown()
                }

                AirIconButton(icon: "minus.circle", title: L10n.t("移除步骤", "Remove Step"), size: CGSize(width: 26, height: 26)) {
                    onRemove()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if isExpanded {
                Divider().padding(.horizontal, 12)
                SuperActionStepParametersView(
                    step: step,
                    availableShortcuts: availableShortcuts,
                    isLoadingShortcuts: isLoadingShortcuts,
                    onRefreshShortcuts: onRefreshShortcuts,
                    onUpdateStep: onUpdateStep
                )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isDropTarget ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.16 : 0.09) : AirTheme.cardFill(scheme))
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : (isHovered || isExpanded ? 0.08 : 0.04)), radius: isHovered || isExpanded ? 6 : 3, y: 1.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isDropTarget
                        ? AirTheme.glacialBlue
                        : (errorMessage != nil ? AirTheme.adaptiveAmber.opacity(0.85) : (isExpanded ? AirTheme.glacialBlue.opacity(0.35) : AirTheme.cardBorder(scheme))),
                    lineWidth: isDropTarget || errorMessage != nil ? 1.5 : 0.9
                )
        )
        .onHover { isIn in
            withAnimation(AirTheme.gentleEase) { isHovered = isIn }
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: SuperActionStepResult.Status) -> some View {
        switch status {
        case .pending: Text(L10n.t("等待", "Pending")).font(AirType.caption).foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .succeeded(let msg): Text(msg).font(AirType.captionMedium).foregroundStyle(.green)
        case .skipped(let msg): Text(msg).font(AirType.captionMedium).foregroundStyle(AirTheme.glacialBlue)
        case .failed(let msg): Text(msg).font(AirType.captionMedium).foregroundStyle(.red)
        }
    }
}
