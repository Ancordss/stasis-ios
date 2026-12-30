import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import StasisShared
import StasisTransport

/// Types allowed by the fileImporter: dynamic UTTypes by extension + `.data` fallback.
enum UploadTypes {
    static let allowedExtensions = ["apk", "apks", "xapk", "apkm", "obb"]

    static var allowedContentTypes: [UTType] {
        var types: [UTType] = []
        for ext in allowedExtensions {
            if let type = UTType(filenameExtension: ext),
               !types.contains(where: { $0.identifier == type.identifier }) {
                types.append(type)
            }
        }
        types.append(.data)
        return types
    }
}

/// Card for an Install Job / upload in progress: progress, Server state, error, and actions.
struct UploadFlowView: View {
    let job: AppModel.InstallJob
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(job.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(action: closeAction) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                        .frame(minWidth: 32, minHeight: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(closeAccessibilityLabel)
            }

            switch job.phase {
            case .uploading:
                uploadStatus
            case .polling(let state):
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(stateLabel(state))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("Cancel Tracking", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Cancel install tracking")
            case .failed(let presentation):
                InlineErrorView(presentation: presentation)
                HStack(spacing: 12) {
                    Button("Retry", action: onRetry)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityLabel("Retry upload")
                    Button("Dismiss", action: onDismiss)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Dismiss upload error")
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var uploadStatus: some View {
        if let progress = job.progress {
            ProgressView(value: progress) {
                Text("Uploading…")
                    .font(.footnote)
            } currentValueLabel: {
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
            }
        } else {
            ProgressView {
                Text("Uploading…")
                    .font(.footnote)
            }
        }
        if let uploaded = job.uploadedBytes, let total = job.totalBytes, total > 0 {
            Text("\(byteText(uploaded)) of \(byteText(total))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Button("Cancel", role: .cancel, action: onCancel)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("Cancel upload")
    }

    private var closeAction: () -> Void {
        if case .failed = job.phase {
            return onDismiss
        }
        return onCancel
    }

    private var closeAccessibilityLabel: String {
        if case .failed = job.phase {
            return "Dismiss failed upload"
        }
        return "Cancel upload"
    }

    private func stateLabel(_ state: AppInstallState) -> String {
        switch state {
        case .validating:
            return "Validating…"
        case .installing:
            return "Installing…"
        case .installed:
            return "Installed"
        case .failed:
            return "Failed"
        }
    }

    private func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

/// Row for a pending Share Extension upload with its file list and actions.
struct SharedUploadRow: View {
    let upload: SharedUpload
    let onUpload: () -> Void
    let onCancel: () -> Void

    private var previewFiles: [SharedUploadManifest.File] {
        Array(upload.manifest.files.prefix(6))
    }

    private var remainingCount: Int {
        max(upload.manifest.files.count - previewFiles.count, 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(upload.manifest.files.first?.filename ?? "Shared Files")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(previewFiles.enumerated()), id: \.offset) { _, file in
                    HStack(spacing: 6) {
                        Image(systemName: file.role == .obb ? "shippingbox" : "doc")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(file.filename)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if file.role == .obb {
                            Text("OBB")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if remainingCount > 0 {
                    Text("+\(remainingCount) more files")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                Button("Upload", action: onUpload)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityLabel("Upload shared files")
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Keep shared files for later")
            }
        }
        .padding(.vertical, 4)
    }

    private var summaryText: String {
        let total = upload.manifest.files.count
        let obbCount = upload.manifest.files.filter { $0.role == .obb }.count
        var text = "\(total) \(total == 1 ? "file" : "files")"
        if obbCount > 0 {
            text += " · \(obbCount) OBB"
        }
        if let source = upload.manifest.sourceApp, !source.isEmpty {
            text += " · \(source)"
        }
        return text
    }
}
