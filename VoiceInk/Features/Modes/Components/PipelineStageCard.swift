// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// MARK: - Pipeline Visual Primitives

struct PipelineStageCard<Content: View>: View {
    let title: String
    let symbol: String
    var showsModelLibrary = false
    let tint: Color
    var badge: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                WorkspaceSectionTitle(title: title, symbol: symbol)
                Spacer(minLength: 4)
                if showsModelLibrary {
                    Button("模型中心") { ModeSetupNavigator.openModelsSettings() }
                        .buttonStyle(.link)
                        .font(.callout)
                }
                if let badge, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(tint.opacity(0.13)))
                        .lineLimit(1)
                }
            }

            Divider().opacity(0.5)

            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(WorkspaceSurface(radius: 14))
    }
}

// SwiftUI resolves these anchors only when a parent requests the button bounds.
// This lets layout tests click the actual option at either workspace width.
struct WorkflowOptionBounds: PreferenceKey {
    static var defaultValue: [ModeWorkflowKind: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [ModeWorkflowKind: Anchor<CGRect>], nextValue: () -> [ModeWorkflowKind: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct PipelineWorkflowOptionCard: View {
    let kind: ModeWorkflowKind
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: kind.iconName)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                Text(kind.title)
                    .font(.callout.weight(.medium)).lineLimit(1)
                    .minimumScaleFactor(0.90)
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .foregroundStyle(isSelected ? WorkspaceSurface.iris : .primary)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                shape.fill(isSelected ? WorkspaceSurface.iris.opacity(0.11)
                           : hovering ? AppTheme.Surface.controlActive : AppTheme.Surface.subtle)
                shape.strokeBorder(isSelected ? WorkspaceSurface.iris.opacity(0.65) : AppTheme.Border.subtle,
                                   lineWidth: isSelected ? 1.25 : 0.75)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(kind.subtitle)
        .anchorPreference(key: WorkflowOptionBounds.self, value: .bounds) { [kind: $0] }
        .accessibilityHint(kind.subtitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
