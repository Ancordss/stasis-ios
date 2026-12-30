import SwiftUI

enum StasisTheme {
    static let brand = Color(red: 0.18, green: 0.42, blue: 0.92)
    static let brandBright = Color(red: 0.30, green: 0.72, blue: 0.95)
    static let success = Color(red: 0.18, green: 0.68, blue: 0.42)
    static let warning = Color(red: 0.95, green: 0.60, blue: 0.16)

    static let brandGradient = LinearGradient(
        colors: [brand, brandBright],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let screenGradient = LinearGradient(
        colors: [
            Color(.systemGroupedBackground),
            brand.opacity(0.07),
            Color(.systemGroupedBackground)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let cardBackground = Color(.secondarySystemGroupedBackground)

    static let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
}

extension View {
    func stasisCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .background(StasisTheme.cardBackground, in: StasisTheme.cardShape)
            .overlay(
                StasisTheme.cardShape
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
    }
}
