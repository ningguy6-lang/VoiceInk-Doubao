import SwiftUI

/// Shared by Home, statistics and the model catalog, including high-contrast mode.
struct WorkspaceSurface: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var tint: Color? = nil
    var radius: CGFloat = 18

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(Self.fill)
            .overlay(shape.fill((tint ?? .clear).opacity(0.055)))
            .overlay(shape.strokeBorder(tint?.opacity(0.48) ?? AppTheme.Border.tint,
                                        lineWidth: contrast == .increased ? 1.6 : 0.65))
            .shadow(color: .black.opacity(0.035), radius: 5, y: 2)
    }

    static let fill = AppTheme.adaptive(
        light: NSColor(white: 1, alpha: 0.92), dark: NSColor(white: 0.16, alpha: 0.94)
    )
    static let iris = AppTheme.adaptive(
        light: NSColor(srgbRed: 0.30, green: 0.34, blue: 0.79, alpha: 1),
        dark: NSColor(srgbRed: 0.69, green: 0.71, blue: 1, alpha: 1)
    )
}

struct WorkspaceSectionTitle: View {
    let title: String
    let symbol: String
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(WorkspaceSurface.iris)
            Text(title).font(.headline)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}
