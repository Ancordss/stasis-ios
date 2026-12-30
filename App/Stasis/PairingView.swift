import SwiftUI
import StasisTransport

struct PairingView: View {
    @Environment(AppModel.self) private var model
    @State private var baseURLText = ""
    @State private var token = ""
    @State private var serverName = ""
    @State private var showScanner = false
    @State private var showManualPairing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(StasisTheme.brandGradient)
                                .frame(width: 84, height: 84)
                                .shadow(color: StasisTheme.brand.opacity(0.30), radius: 14, y: 6)
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 38, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .accessibilityHidden(true)
                        Text("Connect your Stasis")
                            .font(.title2.weight(.bold))
                        Text("Generate a QR from the Server and scan it. That's it: no need to type a URL or token.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)

                    Button {
                        showScanner = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "qrcode.viewfinder")
                            Text("Scan QR")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(StasisTheme.brand)
                    .controlSize(.large)
                    .disabled(model.isCompletingPairing || model.isProbing)
                    .accessibilityLabel("Scan QR")

                    if model.isCompletingPairing {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Pairing…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Pairing with the Server")
                    }
                }

                if let error = model.pairingError {
                    Section {
                        InlineErrorView(presentation: error)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                }

                if let probe = model.probeResult {
                    Section {
                        ProbeConfirmationView(
                            fingerprint: probe.observedFingerprintHex,
                            isSystemTrusted: probe.isSystemTrusted,
                            isConfirming: model.isCompletingPairing,
                            onConfirm: confirmPairing,
                            onCancel: { model.cancelProbe() }
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    } header: {
                        Text("Security Verification")
                    }
                }

                Section {
                    Button {
                        withAnimation {
                            showManualPairing.toggle()
                        }
                    } label: {
                        HStack {
                            Text("Set Up Manually")
                            Spacer()
                            Image(systemName: showManualPairing ? "chevron.up" : "chevron.down")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Set Up Manually")

                    if showManualPairing {
                        TextField("https://host:port", text: $baseURLText)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .disabled(fieldsLocked)
                            .accessibilityLabel("Server base URL")
                        SecureField("Token", text: $token)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .disabled(fieldsLocked)
                            .accessibilityLabel("Server token")
                        TextField("Name (optional)", text: $serverName)
                            .textInputAutocapitalization(.sentences)
                            .autocorrectionDisabled()
                            .disabled(fieldsLocked)
                            .accessibilityLabel("Server name")

                        if model.probeResult == nil {
                            Button(action: { model.probe(baseURLText: baseURLText) }) {
                                HStack(spacing: 8) {
                                    if model.isProbing {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                    Text(model.isProbing ? "Connecting…" : "Connect")
                                        .frame(maxWidth: .infinity, alignment: .center)
                                }
                            }
                            .disabled(model.isProbing)
                            .accessibilityLabel(model.isProbing ? "Connecting to the Server" : "Connect to the Server")

                            if model.isProbing {
                                Button("Cancel", role: .cancel) {
                                    model.cancelProbe()
                                }
                                .frame(maxWidth: .infinity, alignment: .center)
                                .accessibilityLabel("Cancel connection")
                            }
                        }
                    }
                } footer: {
                    Text("The URL must use HTTPS. With a public QR the system CA is validated; on a Server with a custom certificate the QR includes the fingerprint to pin.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(StasisTheme.screenGradient.ignoresSafeArea())
            .navigationTitle("Stasis")
            .sheet(isPresented: $showScanner) {
                QRScannerSheet { rawCode in
                    showScanner = false
                    model.pairFromQR(rawValue: rawCode)
                }
            }
        }
    }

    private var fieldsLocked: Bool {
        model.isProbing || model.isCompletingPairing || model.probeResult != nil
    }

    private func confirmPairing() {
        guard let probe = model.probeResult else { return }
        let base = baseURLText
        let bearer = token
        let name = serverName
        let pin = probe.isSystemTrusted
            ? PinnedURLSession.systemCATrustPin(observedFingerprintHex: probe.observedFingerprintHex)
            : probe.observedFingerprintHex
        Task {
            await model.completePairing(baseURLText: base, token: bearer, confirmedPin: pin, name: name)
        }
    }
}

private struct ProbeConfirmationView: View {
    let fingerprint: String
    let isSystemTrusted: Bool
    let isConfirming: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Health OK — the Server responded to /healthz", systemImage: "checkmark.seal.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
                .accessibilityElement(children: .combine)

            Text("Observed TLS fingerprint (SHA-256):")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text(fingerprint)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .accessibilityLabel("Observed fingerprint")
                .accessibilityValue(fingerprint)
                .accessibilityHint("Long press to copy")

            if isSystemTrusted {
                Text("Public certificate (system CA). The fingerprint is informational: the TLS chain and hostname are validated automatically and survive renewals. Confirm to save the profile and token.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("Compare this value with tls_fingerprint in the Server log or with GET /v1/status. If it matches, confirm to save the pin and token.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if isConfirming {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Confirming…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                Button(action: onConfirm) {
                    Text("Confirm")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isConfirming)
                .accessibilityLabel("Confirm fingerprint and pair")

                Button("Cancel", role: .cancel, action: onCancel)
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.bordered)
                    .disabled(isConfirming)
                    .accessibilityLabel("Cancel pairing")
            }
            .controlSize(.large)
        }
        .padding(.vertical, 4)
    }
}
