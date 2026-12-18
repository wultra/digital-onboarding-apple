//
// Copyright 2026 Wultra s.r.o.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions
// and limitations under the License.
//

#if ENABLE_NFC_SCANNING
import PowerAuth2
import UIKit
import WultraPowerAuthNetworking

/// Coordinates integrated NFC scanning for a single `WDOVerificationService` instance.
///
/// Owns the re-entrancy guard (preventing overlapping scans or launching a new scan while a
/// cancelled vendor UI is still presented), the vendor SDK adapter, and the backend transport.
/// Isolated to `@MainActor` because both UI presentation and re-entrancy checks happen on the main thread.
@MainActor
internal final class NFCScanningController {

    /// Adapter isolating the vendor NFC scanning SDK.
    let adapter: NFCScanningAdapter

    /// Backend transport for token retrieval, document verification, and status polling.
    let backend: NFCScanBackend

    /// `true` while an `executeNFCScan` orchestration is actively running inside `runExclusive(_:)`.
    private var isRunning = false

    /// Creates the controller
    ///
    /// - Parameters:
    ///   - adapter: Adapter isolating the vendor NFC scanning SDK.
    ///   - backend: Backend transport for token retrieval, document verification, and status polling.
    init(adapter: NFCScanningAdapter, backend: NFCScanBackend) {
        self.adapter = adapter
        self.backend = backend
    }

    /// `true` when either an orchestration is in flight or the vendor scanner UI is still active
    /// (for example, after the Swift `Task` was cancelled while the vendor UI remained on screen).
    var isBusy: Bool { isRunning || adapter.isVendorSessionActive }

    /// Starts the exclusive integrated NFC scan flow for `service`, reporting terminal errors
    /// and user cancellation via `progressCallback`.
    func start(
        service: WDOVerificationService,
        from presenter: UIViewController,
        configuration: WDONFCScanConfiguration,
        progressCallback: (@MainActor (WDONFCScanStatus) -> Void)?
    ) async throws -> WDOVerificationService.Success {
        do {
            try Task.checkCancellation()
            return try await runExclusive {
                try await execute(
                    service: service,
                    from: presenter,
                    configuration: configuration,
                    progress: progressCallback
                )
            }
        } catch let error as WDONFCScanError {
            progressCallback?(error.reason == .userCancelled ? .userCancel : .error(error))
            throw error
        }
    }

    // MARK: - Private

    /// Runs `work` exclusively, throwing `WDONFCScanError(reason: .alreadyInProgress)` if another
    /// scan or vendor UI session is currently active.
    private func runExclusive<T>(_ work: () async throws -> T) async throws -> T {
        guard !isBusy else {
            throw WDONFCScanError(reason: .alreadyInProgress)
        }
        isRunning = true
        defer { isRunning = false }
        return try await work()
    }

    private func execute(
        service: WDOVerificationService,
        from presenter: UIViewController,
        configuration: WDONFCScanConfiguration,
        progress: (@MainActor (WDONFCScanStatus) -> Void)?
    ) async throws -> WDOVerificationService.Success {
        // Capture a flow snapshot up front so we can detect if the verification process is
        // restarted, cancelled, switched, or reselected while any async step is in flight.
        let snapshot = service.flow.snapshot
        guard case .scanDocument(let process) = snapshot.state, let processId = snapshot.processId else {
            throw WDONFCScanError(reason: .invalidState)
        }
        guard let type = process.nextDocumentToScan?.type else {
            throw WDONFCScanError(reason: .missingDocumentToScan)
        }
        guard type == "ID_CARD" || type == "PASSPORT" else {
            throw WDONFCScanError(reason: .unsupportedDocument)
        }
        guard adapter.isNFCSupported else {
            throw WDONFCScanError(reason: .nfcNotSupported)
        }

        // Re-check both task cancellation and flow staleness at every suspension boundary.
        func checkFlow() throws {
            try Task.checkCancellation()
            guard service.flow.isCurrent(snapshot) else { throw WDONFCScanError(reason: .invalidState) }
        }

        // Tracks which phase failed so unexpected/network errors are wrapped with the right reason.
        var failureReason = WDONFCScanError.Reason.tokenRetrievalFailed
        do {
            // 1. Fetch provider session credentials from the onboarding backend.
            progress?(.initiating)
            try checkFlow()
            let attributes = try await backend.initAttributes(processId: processId)
            try checkFlow()
            let credentials = try Self.parseSessionCredentials(from: attributes, fallbackBaseUrl: configuration.baseUrl)

            // 2. Launch the vendor NFC scanning UI and wait for the provider session result.
            failureReason = .vendorError
            progress?(.scanning)
            try checkFlow()
            let result = try await adapter.runScan(
                from: presenter, credentials: credentials, documentType: type, configuration: configuration
            )
            try checkFlow()
            let scan: NFCScanAdapterSuccess
            switch result {
            case .success(let success): scan = success
            case .userCancelled: throw WDONFCScanError(reason: .userCancelled)
            case .failure(let error): throw error
            }

            // 3. Submit the provider session to the backend. If the backend marks the document
            //    as `.failed` (transient provider fetch failure), retry up to 3 total attempts
            //    reusing the same `providerSessionId` without making the user re-scan.
            failureReason = .confirmationUploadFailed
            progress?(.uploading)
            let request = DocumentVerifyRequest(processId: processId, type: type, providerSessionId: scan.sessionId, country: scan.country)
            let maxAttempts = 3
            for attempt in 1...maxAttempts {
                try checkFlow()
                try await backend.verifyDocument(request)
                try checkFlow()
                guard attempt < maxAttempts else { break }
                let documents = try await backend.fetchDocumentsStatus(processId: processId)
                try checkFlow()
                // Only retry when the latest attempt for this document type is `.failed`.
                guard documents.last(where: { $0.type == type })?.status == .failed else { break }
            }
        } catch is CancellationError {
            // Propagate cooperative cancellation untouched (no progress error, no state mutation).
            throw CancellationError()
        } catch {
            // If the flow moved on while failing, report `.invalidState` without mutating newer state.
            try checkFlow()
            if let scanError = error as? WDONFCScanError { throw scanError }
            var cause = error
            if let networkError = error as? WPNError {
                // Check PowerAuth activation status just like standard service endpoints do.
                let (failure, status): (WDOVerificationService.Fail, PowerAuthActivationStatus?) = try await CancellableAsyncOperation.run { done in
                    service.resolveFailure(networkError) { done(($0, $1)) }
                    return nil
                }
                try checkFlow()
                if let status {
                    service.delegate?.powerAuthActivationStatusChanged(service, status: status)
                }
                cause = failure
            }
            // Publish any fallback verification state carried by `Fail` (e.g. `.failed` or `.endstate`).
            if let state = (cause as? WDOVerificationService.Fail)?.state, !service.recordStateUpdate(state, ifCurrent: snapshot) {
                throw WDONFCScanError(reason: .invalidState)
            }
            throw WDONFCScanError(reason: failureReason, originalError: cause)
        }

        // 4. Advance the verification state to `.processing(.documentUpload)` unless the flow became stale.
        try Task.checkCancellation()
        let nextState = WDOVerificationState.processing(.documentUpload)
        guard service.recordStateUpdate(nextState, ifCurrent: snapshot) else {
            throw WDONFCScanError(reason: .invalidState)
        }
        progress?(.finished)
        return WDOVerificationService.Success(nextState)
    }

    internal static func parseSessionCredentials(
        from attributes: [String: String],
        fallbackBaseUrl: URL?
    ) throws -> NFCScanSessionCredentials {
        guard let token = attributes["readid-access-token"], !token.isEmpty,
              let opaqueID = attributes["readid-opaque-id"], !opaqueID.isEmpty,
              let baseUrl = attributes["readid-base-url"] ?? fallbackBaseUrl?.absoluteString else {
            throw WDONFCScanError(reason: .missingSessionAttributes)
        }
        guard let url = URL(string: baseUrl), url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
            throw WDONFCScanError(reason: .invalidConfiguration)
        }
        return NFCScanSessionCredentials(oauthToken: token, opaqueID: opaqueID, baseUrl: url)
    }
}
#endif
