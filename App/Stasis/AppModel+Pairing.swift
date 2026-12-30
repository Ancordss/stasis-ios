import Foundation
import StasisTransport

@MainActor
extension AppModel {
    // MARK: - Pairing

    func probe(baseURLText: String) {
        probeTask?.cancel()
        probeTask = nil
        pairingError = nil
        probeResult = nil
        isProbing = false

        let trimmed = baseURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            pairingError = ErrorPresentation(
                title: "Invalid URL",
                message: "Enter the Server base URL, for example https://stasis.example.com:8443.",
                action: .none
            )
            return
        }

        isProbing = true
        probeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.pairingService.probe(baseURL: url)
                guard !Task.isCancelled else { return }
                self.probeResult = result
                self.isProbing = false
                self.probeTask = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.isProbing = false
                self.probeTask = nil
                if let apiError = error as? APIError, apiError == .cancelled { return }
                self.pairingError = ErrorPresentation.from(error)
            }
        }
    }

    func cancelProbe() {
        probeTask?.cancel()
        probeTask = nil
        isProbing = false
        probeResult = nil
        pairingError = nil
    }

    /// One-step pairing from the Server QR: probes TLS,
    /// redeems the single-use code, and persists profile + token + status.
    func pairFromQR(rawValue: String) {
        guard !isCompletingPairing else { return }
        pairingError = nil
        probeResult = nil
        isProbing = false
        probeTask?.cancel()
        probeTask = nil

        guard let payload = PairingQRPayload(rawValue: rawValue) else {
            pairingError = ErrorPresentation(
                title: "Invalid QR",
                message: "The scanned code is not a Stasis pairing QR.",
                action: .none
            )
            return
        }

        isCompletingPairing = true
        qrPairTask?.cancel()
        qrPairTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.pairingService.pairFromQR(payload)
                guard !Task.isCancelled else { return }
                guard let storedToken = try self.pairingService.token(for: result.profile.id),
                      !storedToken.isEmpty else {
                    throw APIError.other(message: "Could not retrieve the saved token")
                }
                self.profile = result.profile
                self.status = result.status
                self.token = storedToken
                self.api = StasisAPI(profile: result.profile, token: storedToken)
                self.probeResult = nil
                self.pairingError = nil
                self.refreshSharedUploads()
                await self.refreshAll()
            } catch {
                if let apiError = error as? APIError, apiError == .cancelled { return }
                if error is CancellationError { return }
                self.pairingError = ErrorPresentation.from(error)
            }
            self.isCompletingPairing = false
            self.qrPairTask = nil
        }
    }

    func completePairing(baseURLText: String, token: String, confirmedPin: String, name: String) async {
        guard !isCompletingPairing else { return }
        pairingError = nil

        let trimmedURL = baseURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, let url = URL(string: trimmedURL) else {
            pairingError = ErrorPresentation(title: "Invalid URL", message: "Enter the Server base URL.", action: .none)
            return
        }
        let bearer = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bearer.isEmpty else {
            pairingError = ErrorPresentation(title: "Token required", message: "Enter the Server token.", action: .none)
            return
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        isCompletingPairing = true
        defer { isCompletingPairing = false }
        do {
            let result = try await pairingService.completePairing(
                baseURL: url,
                token: bearer,
                confirmedFingerprintHex: confirmedPin,
                name: trimmedName.isEmpty ? nil : trimmedName
            )
            profile = result.profile
            status = result.status
            self.token = bearer
            api = StasisAPI(profile: result.profile, token: bearer)
            probeResult = nil
            pairingError = nil
            refreshSharedUploads()
            await refreshAll()
        } catch {
            if let apiError = error as? APIError, apiError == .cancelled { return }
            if error is CancellationError { return }
            pairingError = ErrorPresentation.from(error)
        }
    }
}
