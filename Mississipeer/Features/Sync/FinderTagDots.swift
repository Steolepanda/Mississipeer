import SwiftUI

/// Finder's tag colors as small overlapping dots, as Finder draws them beside a
/// name (DEC-0044).
struct FinderTagDots: View {
    let colors: [FinderTagColor]

    var body: some View {
        if !colors.isEmpty {
            HStack(spacing: -4) {
                ForEach(colors, id: \.self) { color in
                    Circle()
                        .fill(color.swiftUIColor)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                        .background(Circle().fill(.background).padding(-1))
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Tags: \(colors.map(\.name).joined(separator: ", "))")
        }
    }
}

extension FinderTagColor {
    var swiftUIColor: Color {
        switch self {
        case .gray: .gray
        case .green: .green
        case .purple: .purple
        case .blue: .blue
        case .yellow: .yellow
        case .red: .red
        case .orange: .orange
        }
    }
}
