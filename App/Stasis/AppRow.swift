import SwiftUI
import UIKit
import StasisTransport

struct AppRow: View {
    let app: StasisTransport.App
    let icon: UIImage?

    var body: some View {
        HStack(spacing: 14) {
            iconView
            VStack(alignment: .leading, spacing: 4) {
                Text(app.label)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(app.package)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                    Text(app.version_name.isEmpty ? "—" : "v\(app.version_name)")
                    if app.version_code > 0 {
                        Text("· \(app.version_code)")
                    }
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(app.label), \(app.package), version \(app.version_name)")
    }

    @ViewBuilder
    private var iconView: some View {
        if let icon {
            Image(uiImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06))
                )
                .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(StasisTheme.brandGradient)
                .frame(width: 56, height: 56)
                .background(
                    StasisTheme.brand.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(StasisTheme.brand.opacity(0.18))
                )
                .accessibilityHidden(true)
        }
    }
}
