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

import Testing
import UIKit
@testable import WultraDigitalOnboarding

// MARK: - Fakes

private struct FakeError: Error {}

private final class FakeBackend: PresenceCheckBackend {
    var presenceCheckProcessId: String? = "process-1"
    var isInPresenceCheckState = true
    var initResult: Result<[String: Any], Error> = .success(["iProovVerificationToken": "token"])
    var submitResult: Result<WDOVerificationService.Success, Error> = .success(.init(.processing(.verifyingPresence)))
    var submitCount = 0
    var initProcessIds: [String] = []
    var submitProcessIds: [String] = []
    var onInit: (() -> Void)?
    var beforeSubmitResult: (() async -> Void)?

    func presenceCheckInit(processId: String) async throws -> [String: Any] {
        initProcessIds.append(processId)
        onInit?()
        return try initResult.get()
    }

    func presenceCheckSubmit(processId: String) async throws -> WDOVerificationService.Success {
        submitCount += 1
        submitProcessIds.append(processId)
        await beforeSubmitResult?()
        return try submitResult.get()
    }
}

@MainActor
private final class FakeSession: PresenceCheckSession {
    var cancelCount = 0
    var onCancel: (() -> Void)?

    func cancel() {
        cancelCount += 1
        onCancel?()
    }
}

@MainActor
private final class FakeProvider: PresenceCheckProvider {
    /// Events emitted synchronously during the launch. When empty, the test drives the events manually.
    var scriptedEvents: [PresenceCheckEvent] = []
    var eventsOnCancel: [PresenceCheckEvent] = []
    var session = FakeSession()
    var launchedURL: URL?
    var launchedToken: String?
    var emit: (@MainActor (PresenceCheckEvent) -> Void)?

    func launch(
        streamingURL: URL,
        token: String,
        options: WDOPresenceCheckConfiguration.Options,
        presenter: UIViewController,
        onEvent: @escaping @MainActor (PresenceCheckEvent) -> Void
    ) -> PresenceCheckSession {
        launchedURL = streamingURL
        launchedToken = token
        emit = onEvent
        session.onCancel = { [eventsOnCancel] in eventsOnCancel.forEach(onEvent) }
        scriptedEvents.forEach(onEvent)
        return session
    }
}

@MainActor
private final class StatusRecorder {
    var statuses: [WDOPresenceCheckStatus] = []
    var names: [String] {
        statuses.map {
            switch $0 {
            case .retrievingToken: "retrievingToken"
            case .starting: "starting"
            case .ready: "ready"
            case .processing: "processing"
            case .uploadingConfirmation: "uploadingConfirmation"
            case .finished: "finished"
            case .userCancel: "userCancel"
            case .error: "error"
            }
        }
    }
}

@MainActor
private final class PresentationSpy: UIViewController {
    private(set) var didPresent = false
    private(set) var didDismiss = false

    override func present(_ viewControllerToPresent: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
        didPresent = true
        completion?()
    }

    override func dismiss(animated: Bool, completion: (() -> Void)? = nil) {
        didDismiss = true
        completion?()
    }
}

// MARK: - Tests

@MainActor
struct IProovPresenterDelegateTests {
    @Test
    func `presented controller keeps the delegate available for dismissal`() throws {
        let presenter = PresentationSpy()
        let presented = PresentationSpy()
        var delegate: IProovPresenterDelegate? = IProovPresenterDelegate(presenter: presenter)
        weak var weakDelegate = delegate

        delegate?.present(iProovViewController: presented, completion: nil)
        delegate = nil

        let dismissalDelegate = try #require(weakDelegate)
        dismissalDelegate.dismiss(iProovViewController: presented, completion: nil)

        #expect(presenter.didPresent)
        #expect(presented.modalPresentationStyle == .fullScreen)
        #expect(presented.didDismiss)
    }
}

@MainActor
struct PresenceCheckRunnerTests {

    private let presenter = UIViewController()

    private func run(
        _ runner: PresenceCheckRunner = PresenceCheckRunner(),
        backend: FakeBackend,
        provider: FakeProvider,
        configuration: WDOPresenceCheckConfiguration = .init(),
        recorder: StatusRecorder
    ) async throws -> WDOVerificationService.Success {
        try await runner.run(
            backend: backend,
            provider: provider,
            presenter: presenter,
            configuration: configuration,
            progressCallback: { recorder.statuses.append($0) }
        )
    }

    private func expectFailure(
        _ reason: WDOPresenceCheckError.Reason,
        recorder: StatusRecorder,
        backend: FakeBackend = FakeBackend(),
        provider: FakeProvider? = nil,
        configuration: WDOPresenceCheckConfiguration = .init()
    ) async {
        do {
            _ = try await run(backend: backend, provider: provider ?? FakeProvider(), configuration: configuration, recorder: recorder)
            Issue.record("Expected \(reason)")
        } catch let error as WDOPresenceCheckError {
            #expect(error.reason == reason)
            #expect(recorder.names.last == "error")
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test
    func `successful flow reports the progress in order and submits`() async throws {
        let backend = FakeBackend()
        let provider = FakeProvider()
        provider.scriptedEvents = [.connecting, .connected, .processing(progress: 0.5, message: "Scanning"), .success]
        let recorder = StatusRecorder()

        let result = try await run(backend: backend, provider: provider, recorder: recorder)

        #expect(recorder.names == ["retrievingToken", "starting", "ready", "processing", "uploadingConfirmation", "finished"])
        #expect(backend.submitCount == 1)
        #expect(provider.launchedToken == "token")
        #expect(provider.launchedURL == WDOPresenceCheckConfiguration().url)
        guard case .processing(.verifyingPresence) = result.state else {
            Issue.record("Unexpected state \(result.state)")
            return
        }
    }

    @Test
    func `iProov failure still submits so the server decides`() async throws {
        let backend = FakeBackend()
        let provider = FakeProvider()
        provider.scriptedEvents = [.failure(feedbackCodes: ["too_dark"])]

        _ = try await run(backend: backend, provider: provider, recorder: StatusRecorder())

        #expect(backend.submitCount == 1)
    }

    @Test
    func `invalid state is rejected`() async {
        let backend = FakeBackend()
        backend.isInPresenceCheckState = false
        await expectFailure(.invalidState, recorder: StatusRecorder(), backend: backend)
    }

    @Test
    func `concurrent call is rejected`() async throws {
        let runner = PresenceCheckRunner()
        let backend = FakeBackend()
        let provider = FakeProvider()
        let recorder = StatusRecorder()

        let first = Task { try await run(runner, backend: backend, provider: provider, recorder: recorder) }
        while provider.emit == nil { await Task.yield() }

        do {
            _ = try await run(runner, backend: FakeBackend(), provider: FakeProvider(), recorder: StatusRecorder())
            Issue.record("Expected alreadyInProgress")
        } catch let error as WDOPresenceCheckError {
            #expect(error.reason == .alreadyInProgress)
        }

        provider.emit?(.success)
        _ = try await first.value
    }

    @Test
    func `token retrieval failure`() async {
        let backend = FakeBackend()
        backend.initResult = .failure(FakeError())
        await expectFailure(.tokenRetrievalFailed, recorder: StatusRecorder(), backend: backend)
    }

    @Test
    func `missing or empty token`() async {
        let backend = FakeBackend()
        backend.initResult = .success([:])
        await expectFailure(.missingVerificationToken, recorder: StatusRecorder(), backend: backend)

        backend.initResult = .success(["iProovVerificationToken": ""])
        await expectFailure(.missingVerificationToken, recorder: StatusRecorder(), backend: backend)
    }

    @Test
    func `streaming URL must be wss with a host`() async {
        for url in ["https://example.com/ws", "wss:///ws"] {
            await expectFailure(
                .invalidStreamingURL,
                recorder: StatusRecorder(),
                configuration: .init(url: URL(string: url)!)
            )
        }
    }

    @Test
    func `server supplied streaming URL is preferred`() async throws {
        let backend = FakeBackend()
        backend.initResult = .success(["iProovVerificationToken": "token", "iProovStreamingURL": "wss://custom.example.com/ws"])
        let provider = FakeProvider()
        provider.scriptedEvents = [.success]

        _ = try await run(backend: backend, provider: provider, recorder: StatusRecorder())

        #expect(provider.launchedURL?.absoluteString == "wss://custom.example.com/ws")
    }

    @Test
    func `supplied but invalid streaming URL is rejected instead of falling back`() async {
        let backend = FakeBackend()
        let provider = FakeProvider()
        backend.initResult = .success(["iProovVerificationToken": "token", "iProovStreamingURL": "wss://["])
        await expectFailure(.invalidStreamingURL, recorder: StatusRecorder(), backend: backend, provider: provider)
        #expect(provider.emit == nil)

        backend.initResult = .success(["iProovVerificationToken": "token", "iProovStreamingURL": 42])
        await expectFailure(.invalidStreamingURL, recorder: StatusRecorder(), backend: backend, provider: provider)
    }

    @Test
    func `init and submit are bound to the captured process`() async throws {
        let backend = FakeBackend()
        let provider = FakeProvider()
        provider.scriptedEvents = [.success]

        _ = try await run(backend: backend, provider: provider, recorder: StatusRecorder())

        #expect(backend.initProcessIds == ["process-1"])
        #expect(backend.submitProcessIds == ["process-1"])
    }

    @Test
    func `cancellation during a failing init reports cancellation`() async {
        let backend = FakeBackend()
        backend.initResult = .failure(FakeError())
        backend.onInit = { withUnsafeCurrentTask { $0?.cancel() } }
        let provider = FakeProvider()
        let recorder = StatusRecorder()

        let task = Task { try await run(backend: backend, provider: provider, recorder: recorder) }
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            Issue.record("Unexpected error \(error)")
        }
        #expect(backend.initProcessIds == ["process-1"])
        #expect(provider.emit == nil)
        #expect(recorder.names == ["retrievingToken", "userCancel"])
    }

    @Test(arguments: [false, true])
    func `cancellation wins over a vendor event delivered before the cancel is processed`(vendorCancelled: Bool) async {
        let backend = FakeBackend()
        let provider = FakeProvider()
        let recorder = StatusRecorder()

        let task = Task { try await run(backend: backend, provider: provider, recorder: recorder) }
        while provider.emit == nil { await Task.yield() }
        task.cancel()
        provider.emit?(vendorCancelled ? .canceled : .error(FakeError()))

        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            Issue.record("Unexpected error \(error)")
        }
        #expect(backend.submitCount == 0)
        #expect(recorder.names == ["retrievingToken", "userCancel"])
    }

    @Test
    func `user cancellation does not submit`() async {
        let backend = FakeBackend()
        let provider = FakeProvider()
        provider.scriptedEvents = [.connecting, .canceled]
        let recorder = StatusRecorder()

        do {
            _ = try await run(backend: backend, provider: provider, recorder: recorder)
            Issue.record("Expected userCancelled")
        } catch let error as WDOPresenceCheckError {
            #expect(error.reason == .userCancelled)
        } catch {
            Issue.record("Unexpected error \(error)")
        }
        #expect(recorder.names == ["retrievingToken", "starting", "userCancel"])
        #expect(backend.submitCount == 0)
    }

    @Test
    func `synchronous terminal launch callback does not retain the finished session`() async throws {
        let provider = FakeProvider()
        provider.scriptedEvents = [.success]
        weak var finishedSession = provider.session

        _ = try await run(backend: FakeBackend(), provider: provider, recorder: StatusRecorder())
        provider.emit = nil
        provider.session = FakeSession()

        #expect(finishedSession == nil)
    }

    @Test
    func `synchronous events from session cancellation are ignored`() async {
        let backend = FakeBackend()
        let provider = FakeProvider()
        provider.eventsOnCancel = [.processing(progress: 0.5, message: "Late progress"), .canceled]
        let recorder = StatusRecorder()

        let task = Task { try await run(backend: backend, provider: provider, recorder: recorder) }
        while provider.emit == nil { await Task.yield() }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(provider.session.cancelCount == 1)
        #expect(backend.submitCount == 0)
        #expect(recorder.names == ["retrievingToken", "userCancel"])
    }

    @Test
    func `task cancellation cancels the session and ignores late events`() async {
        let backend = FakeBackend()
        let provider = FakeProvider()
        let recorder = StatusRecorder()

        let task = Task { try await run(backend: backend, provider: provider, recorder: recorder) }
        while provider.emit == nil { await Task.yield() }
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            Issue.record("Unexpected error \(error)")
        }

        provider.emit?(.success)
        provider.emit?(.error(FakeError()))
        #expect(provider.session.cancelCount == 1)
        #expect(backend.submitCount == 0)
        #expect(recorder.names.last == "userCancel")
    }

    @Test(arguments: [false, true])
    func `cancellation before init skips the backend and provider`(cancelFromProgress: Bool) async {
        let backend = FakeBackend()
        let provider = FakeProvider()
        let recorder = StatusRecorder()

        let task = Task {
            if !cancelFromProgress {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return try await PresenceCheckRunner().run(
                backend: backend,
                provider: provider,
                presenter: presenter,
                configuration: .init(),
                progressCallback: { status in
                    recorder.statuses.append(status)
                    if cancelFromProgress, case .retrievingToken = status {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
            )
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(backend.initProcessIds.isEmpty)
        #expect(provider.emit == nil)
        #expect(backend.submitCount == 0)
        #expect(recorder.names == ["retrievingToken", "userCancel"])
    }

    @Test
    func `vendor error`() async {
        let provider = FakeProvider()
        provider.scriptedEvents = [.error(FakeError())]
        await expectFailure(.vendorError, recorder: StatusRecorder(), provider: provider)
    }

    @Test
    func `confirmation upload failure`() async {
        let backend = FakeBackend()
        backend.submitResult = .failure(FakeError())
        let provider = FakeProvider()
        provider.scriptedEvents = [.success]
        await expectFailure(.confirmationUploadFailed, recorder: StatusRecorder(), backend: backend, provider: provider)
    }

    @Test
    func `cancelling from the uploading confirmation callback skips submit`() async {
        let backend = FakeBackend()
        let provider = FakeProvider()
        provider.scriptedEvents = [.success]
        let recorder = StatusRecorder()

        let task = Task {
            try await PresenceCheckRunner().run(
                backend: backend,
                provider: provider,
                presenter: presenter,
                configuration: .init(),
                progressCallback: { status in
                    recorder.statuses.append(status)
                    if case .uploadingConfirmation = status {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
            )
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(backend.submitCount == 0)
        #expect(recorder.names == ["retrievingToken", "uploadingConfirmation", "userCancel"])
    }

    @Test(arguments: [false, true])
    func `cancellation during submit wins over its result`(submitFails: Bool) async {
        let backend = FakeBackend()
        if submitFails {
            backend.submitResult = .failure(FakeError())
        }
        backend.beforeSubmitResult = {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let provider = FakeProvider()
        provider.scriptedEvents = [.success]
        let recorder = StatusRecorder()

        let task = Task { try await run(backend: backend, provider: provider, recorder: recorder) }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(backend.submitCount == 1)
        #expect(recorder.names == ["retrievingToken", "uploadingConfirmation", "userCancel"])
    }

    @Test
    func `process change during the check is rejected before submit`() async {
        let backend = FakeBackend()
        let provider = FakeProvider()
        provider.scriptedEvents = [.success]
        backend.onInit = { backend.presenceCheckProcessId = "process-2" }
        await expectFailure(.invalidState, recorder: StatusRecorder(), backend: backend, provider: provider)
        #expect(backend.submitCount == 0)
    }
}

#endif
