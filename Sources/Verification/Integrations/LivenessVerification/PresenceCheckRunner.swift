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

#if ENABLE_LIVENESS_VERIFICATION

import UIKit

/// Orchestrates the whole presence check flow. One instance per service guards against concurrent runs.
@MainActor
final class PresenceCheckRunner {

    static let tokenKey = "iProovVerificationToken"
    static let streamingURLKey = "iProovStreamingURL"

    private var isRunning = false

    nonisolated init() {}

    func run(
        backend: PresenceCheckBackend,
        provider: PresenceCheckProvider,
        presenter: UIViewController,
        configuration: WDOPresenceCheckConfiguration,
        progressCallback: (@MainActor (WDOPresenceCheckStatus) -> Void)?
    ) async throws -> WDOVerificationService.Success {

        func fail(_ reason: WDOPresenceCheckError.Reason, _ original: Error? = nil) -> WDOPresenceCheckError {
            let error = WDOPresenceCheckError(reason: reason, originalError: original)
            progressCallback?(.error(error))
            return error
        }

        guard !isRunning else {
            throw fail(.alreadyInProgress)
        }
        isRunning = true
        defer { isRunning = false }

        guard backend.isInPresenceCheckState, let processId = backend.presenceCheckProcessId else {
            throw fail(.invalidState)
        }

        // 1. Initialize on the server
        progressCallback?(.retrievingToken)
        try Self.throwIfCancelled(progressCallback)
        let attributes: [String: Any]
        do {
            attributes = try await backend.presenceCheckInit(processId: processId)
        } catch {
            try Self.throwIfCancelled(progressCallback)
            D.error("Presence check initialization failed: \(error)")
            throw fail(.tokenRetrievalFailed, error)
        }
        try Self.throwIfCancelled(progressCallback)

        guard let token = attributes[Self.tokenKey] as? String, !token.isEmpty else {
            throw fail(.missingVerificationToken)
        }

        var url = configuration.url
        if let supplied = attributes[Self.streamingURLKey] {
            // A supplied URL is never silently replaced by the configured one
            guard let string = supplied as? String, let serverURL = URL(string: string) else {
                throw fail(.invalidStreamingURL)
            }
            url = serverURL
        }
        guard url.scheme?.lowercased() == "wss", let host = url.host, !host.isEmpty else {
            throw fail(.invalidStreamingURL)
        }

        // 2. Run the liveness check
        do {
            try await launch(
                provider: provider,
                url: url,
                token: token,
                presenter: presenter,
                options: configuration.options,
                progressCallback: progressCallback
            )
        } catch let error as WDOPresenceCheckError {
            try Self.throwIfCancelled(progressCallback)
            if error.reason == .userCancelled {
                progressCallback?(.userCancel)
                throw error
            }
            throw fail(error.reason, error.originalError)
        } catch {
            try Self.throwIfCancelled(progressCallback)
            throw fail(.vendorError, error)
        }

        // 3. Confirm to the server
        try Self.throwIfCancelled(progressCallback)
        guard backend.presenceCheckProcessId == processId else {
            throw fail(.invalidState)
        }
        progressCallback?(.uploadingConfirmation)
        try Self.throwIfCancelled(progressCallback)
        let result: WDOVerificationService.Success
        do {
            result = try await backend.presenceCheckSubmit(processId: processId)
        } catch {
            try Self.throwIfCancelled(progressCallback)
            D.error("Presence check confirmation failed: \(error)")
            throw fail(.confirmationUploadFailed, error)
        }
        try Self.throwIfCancelled(progressCallback)
        progressCallback?(.finished)
        return result
    }

    // MARK: - Private

    private static func throwIfCancelled(_ progressCallback: (@MainActor (WDOPresenceCheckStatus) -> Void)?) throws {
        if Task.isCancelled {
            progressCallback?(.userCancel)
            throw CancellationError()
        }
    }

    /// Launches the liveness session and waits for its end. Both `success` and `failure` end normally,
    /// because the server decides about the result when the confirmation is submitted.
    private func launch(
        provider: PresenceCheckProvider,
        url: URL,
        token: String,
        presenter: UIViewController,
        options: WDOPresenceCheckConfiguration.Options,
        progressCallback: (@MainActor (WDOPresenceCheckStatus) -> Void)?
    ) async throws {

        let box = LaunchBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                box.continuation = continuation
                if Task.isCancelled {
                    box.cancel()
                    return
                }
                let session = provider.launch(
                    streamingURL: url,
                    token: token,
                    options: options,
                    presenter: presenter
                ) { event in
                    box.handle(event, progressCallback)
                }
                box.attach(session)
            }
        } onCancel: {
            Task { @MainActor in box.cancel() }
        }
    }
}

/// Holds the state of a single liveness session and makes sure that it finishes only once.
@MainActor
private final class LaunchBox {

    var continuation: CheckedContinuation<Void, Error>?
    private var session: PresenceCheckSession?
    private var isFinished = false

    func attach(_ session: PresenceCheckSession) {
        guard !isFinished else { return }
        self.session = session
    }

    func handle(_ event: PresenceCheckEvent, _ progressCallback: (@MainActor (WDOPresenceCheckStatus) -> Void)?) {
        guard !isFinished else { return }
        switch event {
        case .connecting:
            progressCallback?(.starting)
        case .connected:
            progressCallback?(.ready)
        case .processing(let progress, let message):
            progressCallback?(.processing(progress: progress, message: message))
        case .success:
            finish(nil)
        case .failure(let codes):
            D.debug("Presence check finished with feedback codes: \(codes)")
            finish(nil)
        case .canceled:
            finish(WDOPresenceCheckError(reason: .userCancelled))
        case .error(let error):
            finish(WDOPresenceCheckError(reason: .vendorError, originalError: error))
        }
    }

    func cancel() {
        guard !isFinished else { return }
        let activeSession = session
        finish(CancellationError())
        activeSession?.cancel()
    }

    private func finish(_ error: Error?) {
        isFinished = true
        session = nil
        let continuation = self.continuation
        self.continuation = nil
        if let error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
    }
}

#endif
