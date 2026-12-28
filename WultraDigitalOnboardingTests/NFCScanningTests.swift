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

import Foundation
import Testing
@testable import WultraDigitalOnboarding

// MARK: - Provider-Session Backend Model & Scan Process Tests (Always Compiled)

struct NFCBackendModelTests {

    @Test
    func `SDKInitResponseAttributes preserves all string attributes and clears ambiguous responseToken`() throws {
        let json = """
        {
            "attributes": {
                "readid-access-token": "eyJhbGciOiJSUzI1NiJ9.token",
                "readid-access-token-expires-in": "3600",
                "readid-base-url": "https://readid.example.com/odata/v1/ODataServlet/",
                "readid-opaque-id": "proc-123"
            }
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(SDKInitResponse.self, from: json)
        #expect(response.attributes.values["readid-access-token"] == "eyJhbGciOiJSUzI1NiJ9.token")
        #expect(response.attributes.values["readid-access-token-expires-in"] == "3600")
        #expect(response.attributes.values["readid-base-url"] == "https://readid.example.com/odata/v1/ODataServlet/")
        #expect(response.attributes.values["readid-opaque-id"] == "proc-123")
        #expect(response.attributes.responseToken == nil)
    }

    @Test
    func `DocumentStatusResponse decodes when overall status reflects a subsequent phase`() throws {
        let json = """
        {
            "documents": [
                {
                    "country": "CZE",
                    "id": "3d9016f6-cec2-4d4e-8713-9691e479e04c",
                    "side": "FRONT",
                    "status": "ACCEPTED",
                    "type": "PASSPORT"
                }
            ],
            "status": "NOT_INITIALIZED"
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(DocumentStatusResponse.self, from: json)
        #expect(response.status == "NOT_INITIALIZED")
        #expect(response.documents.count == 1)
        #expect(response.documents.first?.status == .accepted)
        #expect(response.documents.first?.type == "PASSPORT")
    }

    @Test
    func `scan process uses latest server row and treats FAILED without errors as rejected`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD", "PASSPORT"])

        // Failed attempt with errors: nil must be rejected (not accepted)
        process.feed([
            Document(filename: nil, id: "doc-1", type: "ID_CARD", side: .front, status: .failed, errors: nil)
        ])
        #expect(process.documents[0].uploadState == .rejected)
        #expect(process.nextDocumentToScan?.type == "ID_CARD")

        // Subsequent retry accepted: latest row wins and nextDocumentToScan advances to PASSPORT
        process.feed([
            Document(filename: nil, id: "doc-1", type: "ID_CARD", side: .front, status: .failed, errors: nil),
            Document(filename: nil, id: "doc-2", type: "ID_CARD", side: .front, status: .accepted, errors: nil)
        ])
        #expect(process.documents[0].sides.count == 1)
        #expect(process.documents[0].sides[0].serverId == "doc-2")
        #expect(process.documents[0].uploadState == .accepted)
        #expect(process.nextDocumentToScan?.type == "PASSPORT")

        // In-progress document is not accepted and is skipped by nextDocumentToScan while pending
        process.feed([
            Document(filename: nil, id: "doc-2", type: "ID_CARD", side: .front, status: .accepted, errors: nil),
            Document(filename: nil, id: "doc-3", type: "PASSPORT", side: .front, status: .inProgress, errors: nil)
        ])
        #expect(process.documents[1].uploadState == .notUploaded)
        #expect(process.nextDocumentToScan == nil)
    }

    @Test
    func `nextDocumentToScan skips pending document when another document is rejected and survives cache restore`() throws {
        let serverDocs = [
            Document(filename: nil, id: "doc-id", type: "ID_CARD", side: .front, status: .inProgress, errors: nil),
            Document(filename: nil, id: "doc-pp", type: "PASSPORT", side: .front, status: .rejected, errors: ["READID_ERROR"])
        ]

        let process = WDOVerificationScanProcess(types: ["ID_CARD", "PASSPORT"])
        process.feed(serverDocs)
        #expect(process.nextDocumentToScan?.type == "PASSPORT")

        let restored = try #require(WDOVerificationScanProcess(cacheData: try process.dataForCache()))
        #expect(restored.nextDocumentToScan?.type == "PASSPORT")
        #expect(restored.documents[0].sides.first?.serverId == "doc-id")
    }
}

// MARK: - Integrated NFC Scanning Tests (ENABLE_NFC_SCANNING Trait)

#if ENABLE_NFC_SCANNING
import PowerAuth2
internal import ReadID_UI
import UIKit
internal import WultraPowerAuthNetworking

@MainActor
private final class MockNFCScanningAdapter: NFCScanningAdapter {
    var isNFCSupported: Bool = true
    var isVendorSessionActive = false
    var runHandler: (@MainActor (UIViewController, NFCScanSessionCredentials, WDODocumentType, WDONFCScanConfiguration) async throws -> NFCScanAdapterResult)?

    private(set) var callCount = 0
    private(set) var lastCredentials: NFCScanSessionCredentials?
    private(set) var lastDocumentType: WDODocumentType?
    private(set) var lastConfiguration: WDONFCScanConfiguration?

    func runScan(
        from presenter: UIViewController,
        credentials: NFCScanSessionCredentials,
        documentType: WDODocumentType,
        configuration: WDONFCScanConfiguration
    ) async throws -> NFCScanAdapterResult {
        callCount += 1
        lastCredentials = credentials
        lastDocumentType = documentType
        lastConfiguration = configuration
        if let runHandler {
            return try await runHandler(presenter, credentials, documentType, configuration)
        }
        return .success(NFCScanAdapterSuccess(sessionId: "mock-session-123", country: "CZE"))
    }
}

@MainActor
private struct MockNFCScanBackend: NFCScanBackend {
    var initAttributesHandler: (@MainActor () async throws -> [String: String])?
    var verifyDocumentHandler: (@MainActor (String, WDODocumentType, String, String?) async throws -> Void)?
    var fetchDocumentsStatusHandler: (@MainActor (String) async throws -> [Document])?

    init(
        initAttributes: (@MainActor () async throws -> [String: String])? = nil,
        verifyDocument: (@MainActor (String, WDODocumentType, String, String?) async throws -> Void)? = nil,
        fetchDocumentsStatus: (@MainActor (String) async throws -> [Document])? = nil
    ) {
        self.initAttributesHandler = initAttributes
        self.verifyDocumentHandler = verifyDocument
        self.fetchDocumentsStatusHandler = fetchDocumentsStatus
    }

    func initAttributes(processId: String) async throws -> [String: String] {
        guard let initAttributesHandler else { throw WPNError(reason: .unknown) }
        return try await initAttributesHandler()
    }

    func verifyDocument(_ request: DocumentVerifyRequest) async throws {
        guard let verifyDocumentHandler else { throw WPNError(reason: .unknown) }
        try await verifyDocumentHandler(request.processId, request.type, request.providerSessionId, request.country)
    }

    func fetchDocumentsStatus(processId: String) async throws -> [Document] {
        guard let fetchDocumentsStatusHandler else { throw WPNError(reason: .unknown) }
        return try await fetchDocumentsStatusHandler(processId)
    }
}

private final class RecordingVerificationDelegate: WDOVerificationServiceDelegate {
    private(set) var states: [WDOVerificationState] = []

    func powerAuthActivationStatusChanged(_ sender: WDOVerificationService, status: PowerAuthActivationStatus) {}

    func verificationStatusChanged(_ sender: WDOVerificationService, status: WDOVerificationState) {
        states.append(status)
    }
}

@MainActor
struct NFCScanningOrchestrationTests {

    private static let dummyPAConfig = "ARDDj6EB6iAUtNmNxKM/BsbaEEs5bP+yVmyjfhQDoox3LDwBAUEEQQ7CWNKAi0EgCfOvd/srfqz4oqhTMLwsT4r7sPLRfqICRw9cCMs/Uoo/F2rIz+KKEcBxbnH9bMk8Ju3K1wmjbA=="

    private static let validAttributes: [String: String] = [
        "readid-access-token": "oauth-token-value",
        "readid-access-token-expires-in": "3600",
        "readid-base-url": "https://readid.example.com/odata/v1/ODataServlet/",
        "readid-opaque-id": "proc-123"
    ]

    private func makeService(
        processId: String = "proc-123",
        state: WDOVerificationState? = .scanDocument(WDOVerificationScanProcess(types: ["PASSPORT"])),
        adapter: MockNFCScanningAdapter? = nil,
        backend: MockNFCScanBackend? = nil
    ) throws -> WDOVerificationService {
        let resolvedAdapter = adapter ?? MockNFCScanningAdapter()
        let paConfig = PowerAuthConfiguration(
            instanceId: "test-\(UUID().uuidString)",
            baseEndpointUrl: "https://example.invalid/enrollment-server",
            configuration: Self.dummyPAConfig
        )
        paConfig.algorithm = .LEGACY_P256
        let pa = try PowerAuthSDK(configuration: paConfig)
        let service = WDOVerificationService(
            powerAuth: pa,
            networkingConfig: .init(baseUrl: URL(string: "https://example.invalid/enrollment-onboarding-server")!)
        )
        service.flow.updateStatus(IdentityStatusResponse(
            processId: processId,
            processType: "onboarding",
            rejectReason: nil,
            status: .inProgress,
            phase: .documentUpload,
            consentRequired: false
        ))
        if let state {
            service.recordStateUpdate(state)
        }
        service.nfcScanning = NFCScanningController(
            adapter: resolvedAdapter,
            backend: backend ?? MockNFCScanBackend()
        )
        return service
    }

    @Test
    func `ReadID flow applies document defaults and configuration overrides`() throws {
        let credentials = try NFCScanningController.parseSessionCredentials(from: Self.validAttributes, fallbackBaseUrl: nil)
        let passport = ReadIDNFCScanningAdapter.buildFlow(credentials: credentials, documentType: "PASSPORT", configuration: .init())
        let card = ReadIDNFCScanningAdapter.buildFlow(credentials: credentials, documentType: "ID_CARD", configuration: .init())
        #expect(passport.allowedDocumentTypes == [.passport])
        #expect(card.allowedDocumentTypes == [.identityCardTD1, .identityCardTD2, .cnis])
        #expect(!passport.shouldShowNFCResult)

        var config = WDONFCScanConfiguration()
        config.options.language = "cs"
        config.options.allowedDocumentTypes = [.identityCardTD2]
        config.options.accessControlOption = .pacePreferred
        config.options.allowedDataGroupsToRead = [.icaoDG1, .icaoDG2]
        config.uiResources.buttonCornerRadius = 12
        let customized = ReadIDNFCScanningAdapter.buildFlow(credentials: credentials, documentType: "ID_CARD", configuration: config)
        #expect(customized.oauthToken == credentials.oauthToken)
        #expect(customized.opaqueID == credentials.opaqueID)
        #expect(customized.baseUrl == credentials.baseUrl.absoluteString)
        #expect(customized.language == "cs")
        #expect(customized.allowedDocumentTypes == [.identityCardTD2])
        #expect(customized.accessControlOption == .pacePreferred)
        #expect(customized.allowedDataGroupsToRead == [.ICAO_DG1, .ICAO_DG2])
        #expect(customized.uiResources.buttonCornerRadius == 12)
    }

    @Test
    func `ReadID errors map to SDK reasons without exposing vendor messages`() {
        let configError = ReadIDNFCScanningAdapter.mapReadIDError(.invalidConfiguration(msg: "vendor details"))
        #expect(configError.reason == .invalidConfiguration)
        #expect(configError.originalError == nil)
        #expect(ReadIDNFCScanningAdapter.mapReadIDError(.nfcNotSupported).reason == .nfcNotSupported)

        let cases: [(FailureReason, WDONFCScanError.Reason)] = [
            (.cameraPermissionDenied, .cameraPermissionDenied), (.noChip, .noChip),
            (.wrongDocumentType, .wrongDocumentType), (.unsupportedDocument, .unsupportedDocument),
            (.nfcAccessControlError, .nfcAccessControlError), (.sessionExpired, .sessionExpired),
            (.tooManyRequestsError, .tooManyRequests), (.backgroundTimeout, .vendorError),
            (.vizCaptureTimeout, .vendorError), (.authorisationError, .vendorError),
            (.serverSessionError, .vendorError), (.sslError, .vendorError), (.connectionError, .vendorError),
            (.nfcError, .vendorError), (.expiredSDK, .vendorError)
        ]
        for (reason, expected) in cases {
            guard case .failure(let error) = ReadIDNFCScanningAdapter.mapFailureReason(reason) else {
                Issue.record("Expected a failure for \(reason)")
                continue
            }
            #expect(error.reason == expected)
        }
        for reason in [FailureReason.userCancelled, .backNavigation] {
            guard case .userCancelled = ReadIDNFCScanningAdapter.mapFailureReason(reason) else {
                Issue.record("Expected cancellation for \(reason)")
                continue
            }
        }
    }

    @Test
    func `sessionId and country validators enforce backend constraints`() {
        #expect(ReadIDNFCScanningAdapter.isValidSessionId("550e8400-e29b-41d4-a716-446655440000"))
        #expect(!ReadIDNFCScanningAdapter.isValidSessionId(""))
        #expect(!ReadIDNFCScanningAdapter.isValidSessionId("bad session!"))
        #expect(!ReadIDNFCScanningAdapter.isValidSessionId(String(repeating: "a", count: 129)))

        #expect(ReadIDNFCScanningAdapter.isValidCountryCode("CZE"))
        #expect(!ReadIDNFCScanningAdapter.isValidCountryCode("D<<"))
        #expect(!ReadIDNFCScanningAdapter.isValidCountryCode("CZ"))
        #expect(!ReadIDNFCScanningAdapter.isValidCountryCode("cze"))
    }

    @Test
    func `parseSessionCredentials validates attributes and baseUrl fallback precedence`() throws {
        // Backend URL takes precedence over fallback
        let fallback = URL(string: "https://fallback.example.com/")!
        let parsed = try NFCScanningController.parseSessionCredentials(
            from: Self.validAttributes,
            fallbackBaseUrl: fallback
        )
        #expect(parsed.oauthToken == "oauth-token-value")
        #expect(parsed.opaqueID == "proc-123")
        #expect(parsed.baseUrl.absoluteString == "https://readid.example.com/odata/v1/ODataServlet/")

        // Fallback URL used when backend omits readid-base-url
        var withoutUrl = Self.validAttributes
        withoutUrl.removeValue(forKey: "readid-base-url")
        let parsedFallback = try NFCScanningController.parseSessionCredentials(
            from: withoutUrl,
            fallbackBaseUrl: fallback
        )
        #expect(parsedFallback.baseUrl == fallback)

        // Missing baseUrl and no fallback -> missingSessionAttributes
        do {
            _ = try NFCScanningController.parseSessionCredentials(from: withoutUrl, fallbackBaseUrl: nil)
            Issue.record("Expected missingSessionAttributes")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .missingSessionAttributes)
        }

        // Missing oauth token -> missingSessionAttributes
        var withoutToken = Self.validAttributes
        withoutToken.removeValue(forKey: "readid-access-token")
        do {
            _ = try NFCScanningController.parseSessionCredentials(from: withoutToken, fallbackBaseUrl: nil)
            Issue.record("Expected missingSessionAttributes")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .missingSessionAttributes)
        }

        // Missing opaque ID -> missingSessionAttributes
        var withoutOpaque = Self.validAttributes
        withoutOpaque.removeValue(forKey: "readid-opaque-id")
        do {
            _ = try NFCScanningController.parseSessionCredentials(from: withoutOpaque, fallbackBaseUrl: nil)
            Issue.record("Expected missingSessionAttributes")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .missingSessionAttributes)
        }

        // Non-HTTPS baseUrl -> invalidConfiguration
        var insecureUrl = Self.validAttributes
        insecureUrl["readid-base-url"] = "http://readid.example.com/"
        do {
            _ = try NFCScanningController.parseSessionCredentials(from: insecureUrl, fallbackBaseUrl: nil)
            Issue.record("Expected invalidConfiguration")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .invalidConfiguration)
        }
    }

    @Test
    func `throws invalidState when service is not in scanDocument state`() async throws {
        let invalidStates: [WDOVerificationState?] = [nil, .intro(consentRequired: false), .documentsToScanSelect, .presenceCheck]
        for state in invalidStates {
            let service = try makeService(state: state)
            var statuses: [WDONFCScanStatus] = []
            do {
                _ = try await service.startNFCScan(from: UIViewController()) { statuses.append($0) }
                Issue.record("Expected invalidState for state \(String(describing: state))")
            } catch let error as WDONFCScanError {
                #expect(error.reason == .invalidState)
                #expect(statuses.count == 1)
                if case .error(let reported) = statuses.first {
                    #expect(reported.reason == .invalidState)
                } else {
                    Issue.record("Expected error status callback")
                }
            }
        }
    }

    @Test
    func `throws missingDocumentToScan when all documents are already accepted`() async throws {
        let process = WDOVerificationScanProcess(types: ["PASSPORT"])
        process.feed([
            Document(filename: nil, id: "1", type: "PASSPORT", side: .front, status: .accepted, errors: nil)
        ])
        let service = try makeService(state: .scanDocument(process))
        do {
            _ = try await service.startNFCScan(from: UIViewController())
            Issue.record("Expected missingDocumentToScan")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .missingDocumentToScan)
        }
    }

    @Test
    func `throws unsupportedDocument for DRIVING_LICENSE before calling init-sdk`() async throws {
        var initCalled = false
        let service = try makeService(
            state: .scanDocument(WDOVerificationScanProcess(types: ["DRIVING_LICENSE"])),
            backend: MockNFCScanBackend(initAttributes: {
                initCalled = true
                return Self.validAttributes
            })
        )
        do {
            _ = try await service.startNFCScan(from: UIViewController())
            Issue.record("Expected unsupportedDocument")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .unsupportedDocument)
            #expect(!initCalled)
        }
    }

    @Test
    func `throws nfcNotSupported without calling init-sdk when hardware lacks NFC`() async throws {
        var initCalled = false
        let adapter = MockNFCScanningAdapter()
        adapter.isNFCSupported = false
        let service = try makeService(
            adapter: adapter,
            backend: MockNFCScanBackend(initAttributes: {
                initCalled = true
                return Self.validAttributes
            })
        )
        do {
            _ = try await service.startNFCScan(from: UIViewController())
            Issue.record("Expected nfcNotSupported")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .nfcNotSupported)
            #expect(!initCalled)
            #expect(adapter.callCount == 0)
        }
    }

    @Test
    func `concurrent calls throw alreadyInProgress`() async throws {
        let adapter = MockNFCScanningAdapter()
        let service = try makeService(
            adapter: adapter,
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in },
                fetchDocumentsStatus: { _ in
                    [Document(filename: nil, id: "1", type: "PASSPORT", side: .front, status: .accepted, errors: nil)]
                }
            )
        )

        adapter.runHandler = { [unowned service] presenter, _, _, _ in
            adapter.runHandler = nil
            do {
                _ = try await service.startNFCScan(from: presenter)
                Issue.record("Expected alreadyInProgress")
            } catch let error as WDONFCScanError {
                #expect(error.reason == .alreadyInProgress)
            }
            return .success(.init(sessionId: "sess-1", country: "CZE"))
        }

        _ = try await service.startNFCScan(from: UIViewController())
        #expect(adapter.callCount == 1)
    }

    @Test(arguments: [true, false])
    func `post-verify fallback state belongs only to its originating flow`(stale: Bool) async throws {
        let response = PowerAuthRestApiErrorResponse()
        response.responseObject = PowerAuthRestApiError()
        response.responseObject?.code = "IDENTITY_VERIFICATION_FAILED"
        response.responseObject?.message = "Verification failed"
        let underlying = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                                 userInfo: [PowerAuthErrorDomain: response])
        let networkError = WPNError(reason: .network_generic, error: underlying)
        let service = try makeService()
        let delegate = RecordingVerificationDelegate()
        service.delegate = delegate
        service.nfcScanning = NFCScanningController(
            adapter: service.nfcScanning.adapter,
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in },
                fetchDocumentsStatus: { [unowned service] _ in
                    if stale { service.recordStateUpdate(.presenceCheck) }
                    throw networkError
                }
            )
        )
        do {
            _ = try await service.startNFCScan(from: UIViewController())
            Issue.record("Expected failure")
        } catch let error as WDONFCScanError {
            if stale {
                #expect(error.reason == .invalidState)
                #expect(delegate.states.count == 1)
                guard case .presenceCheck = service.flow.snapshot.state,
                      case .presenceCheck = delegate.states.first else {
                    Issue.record("Replaced a newer state")
                    return
                }
            } else {
                #expect(error.reason == .confirmationUploadFailed)
                let failure = try #require(error.originalError as? WDOVerificationService.Fail)
                #expect(failure.cause === networkError)
                #expect(delegate.states.count == 1)
                guard case .failed = failure.state,
                      case .failed = service.flow.snapshot.state,
                      case .failed = delegate.states.first else {
                    Issue.record("Expected a failed verification state")
                    return
                }
            }
        }
    }

    @Test
    func `init-sdk failure emits tokenRetrievalFailed and preserves originalError`() async throws {
        let underlying = WDOVerificationService.Fail(WPNError(reason: .network_generic))
        let service = try makeService(
            backend: MockNFCScanBackend(initAttributes: { throw underlying })
        )
        do {
            _ = try await service.startNFCScan(from: UIViewController())
            Issue.record("Expected tokenRetrievalFailed")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .tokenRetrievalFailed)
            #expect(error.originalError as? WDOVerificationService.Fail === underlying)
        }
    }

    @Test
    func `user cancellation emits userCancel status and throws userCancelled`() async throws {
        let adapter = MockNFCScanningAdapter()
        adapter.runHandler = { _, _, _, _ in .userCancelled }
        var verifyCalled = false
        let service = try makeService(
            adapter: adapter,
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in verifyCalled = true }
            )
        )

        var statuses: [String] = []
        do {
            _ = try await service.startNFCScan(from: UIViewController()) { status in
                statuses.append(Self.statusLabel(status))
            }
            Issue.record("Expected userCancelled")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .userCancelled)
            #expect(!verifyCalled)
            #expect(statuses == ["initiating", "scanning", "userCancel"])
        }
    }

    @Test
    func `adapter failure emits single error status and throws without calling verify`() async throws {
        let adapter = MockNFCScanningAdapter()
        adapter.runHandler = { _, _, _, _ in .failure(WDONFCScanError(reason: .noChip)) }
        var verifyCalled = false
        let service = try makeService(
            adapter: adapter,
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in verifyCalled = true }
            )
        )

        var statuses: [String] = []
        do {
            _ = try await service.startNFCScan(from: UIViewController()) { status in
                statuses.append(Self.statusLabel(status))
            }
            Issue.record("Expected noChip error")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .noChip)
            #expect(!verifyCalled)
            #expect(statuses == ["initiating", "scanning", "error:noChip"])
        }
    }

    @Test(arguments: ["processChange", "reselect", "clear"])
    func `flow invalidation during scan aborts with invalidState before verify`(_ mutation: String) async throws {
        let adapter = MockNFCScanningAdapter()
        var verifyCalled = false
        let service = try makeService(
            processId: "proc-123",
            adapter: adapter,
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in verifyCalled = true }
            )
        )
        adapter.runHandler = { _, _, _, _ in
            switch mutation {
            case "processChange":
                service.flow.updateStatus(IdentityStatusResponse(
                    processId: "proc-different",
                    processType: "onboarding",
                    rejectReason: nil,
                    status: .inProgress,
                    phase: .documentUpload,
                    consentRequired: false
                ))
            case "reselect":
                service.documentsSetSelectedTypes(types: ["ID_CARD"]) { _ in }
            default:
                service.flow.updateStatus(nil)
            }
            return .success(NFCScanAdapterSuccess(sessionId: "sess-1", country: "CZE"))
        }

        do {
            _ = try await service.startNFCScan(from: UIViewController())
            Issue.record("Expected invalidState")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .invalidState)
            #expect(!verifyCalled)
        }
    }

    @Test
    func `state advancing during verify stops retries and preserves newer state`() async throws {
        var verifyCount = 0
        var statusCount = 0
        let service = try makeService(
            processId: "proc-123",
            state: .scanDocument(WDOVerificationScanProcess(types: ["PASSPORT"]))
        )
        service.nfcScanning = NFCScanningController(
            adapter: service.nfcScanning.adapter,
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in
                    verifyCount += 1
                    service.recordStateUpdate(.presenceCheck)
                },
                fetchDocumentsStatus: { _ in
                    statusCount += 1
                    return [Document(filename: nil, id: "d-1", type: "PASSPORT", side: .front, status: .failed, errors: nil)]
                }
            )
        )

        do {
            _ = try await service.startNFCScan(from: UIViewController())
            Issue.record("Expected invalidState")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .invalidState)
            #expect(verifyCount == 1)
            #expect(statusCount == 0)
            if case .presenceCheck = service.flow.snapshot.state {
                // Newer state was preserved
            } else {
                Issue.record("Expected .presenceCheck state to remain untouched")
            }
        }
    }

    @Test
    func `ReadIDNFCScanningAdapter cancels suspended scan immediately and handles late callback safely`() async throws {
        let adapter = ReadIDNFCScanningAdapter()
        var capturedCompletion: (@MainActor (NFCScanAdapterResult) -> Void)?

        adapter.identifyLauncher = { _, _, _, _, completion in
            capturedCompletion = completion
            withUnsafeCurrentTask { $0?.cancel() }
        }

        let credentials = NFCScanSessionCredentials(
            oauthToken: "token",
            opaqueID: "proc-123",
            baseUrl: URL(string: "https://readid.example.com/")!
        )

        let task = Task { @MainActor in
            try await adapter.runScan(
                from: UIViewController(),
                credentials: credentials,
                documentType: "PASSPORT",
                configuration: WDONFCScanConfiguration()
            )
        }

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(adapter.isVendorSessionActive)
        let lateCallback = try #require(capturedCompletion)

        // Vendor UI is still active until its callback arrives, so overlapping scan must be rejected
        do {
            _ = try await adapter.runScan(
                from: UIViewController(),
                credentials: credentials,
                documentType: "PASSPORT",
                configuration: WDONFCScanConfiguration()
            )
            Issue.record("Expected alreadyInProgress while vendor session remains active")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .alreadyInProgress)
        }

        // Deliver late vendor callback: must not crash and must release the active session lock
        lateCallback(.success(NFCScanAdapterSuccess(sessionId: "late-sess", country: "CZE")))
        #expect(!adapter.isVendorSessionActive)

        // Subsequent scan can now succeed normally
        adapter.identifyLauncher = { _, _, _, _, completion in
            completion(.success(NFCScanAdapterSuccess(sessionId: "fresh-sess", country: "CZE")))
        }
        let result = try await adapter.runScan(
            from: UIViewController(),
            credentials: credentials,
            documentType: "PASSPORT",
            configuration: WDONFCScanConfiguration()
        )
        if case .success(let success) = result {
            #expect(success.sessionId == "fresh-sess")
        } else {
            Issue.record("Expected fresh scan to succeed after late callback released lock")
        }
    }

    @Test(arguments: ["init", "verify", "status"])
    func `cancellation takes precedence over a backend failure`(_ stage: String) async throws {
        var statuses: [String] = []
        func cancelIfRequested(_ name: String) throws {
            guard name == stage else { return }
            withUnsafeCurrentTask { $0?.cancel() }
            throw WPNError(reason: .canceled)
        }
        let service = try makeService(
            backend: MockNFCScanBackend(
                initAttributes: {
                    try cancelIfRequested("init")
                    return Self.validAttributes
                },
                verifyDocument: { _, _, _, _ in try cancelIfRequested("verify") },
                fetchDocumentsStatus: { _ in
                    try cancelIfRequested("status")
                    return []
                }
            )
        )

        let task = Task { @MainActor in
            try await service.startNFCScan(from: UIViewController()) { status in
                statuses.append(Self.statusLabel(status))
            }
        }

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!service.nfcScanning.isBusy)
        #expect(!statuses.contains("finished"))
        #expect(!statuses.contains { $0.hasPrefix("error:") })
    }

    @Test
    func `happy path executes full sequence and notifies delegate`() async throws {
        let adapter = MockNFCScanningAdapter()
        adapter.runHandler = { _, _, _, _ in
            .success(NFCScanAdapterSuccess(sessionId: "session-happy-1", country: "CZE"))
        }
        var verifyCalls: [(String, WDODocumentType, String, String?)] = []
        let service = try makeService(
            processId: "proc-123",
            state: .scanDocument(WDOVerificationScanProcess(types: ["PASSPORT"])),
            adapter: adapter,
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { processId, type, sessionId, country in
                    verifyCalls.append((processId, type, sessionId, country))
                },
                fetchDocumentsStatus: { _ in
                    [Document(filename: nil, id: "doc-1", type: "PASSPORT", side: .front, status: .accepted, errors: nil)]
                }
            )
        )
        let delegate = RecordingVerificationDelegate()
        service.delegate = delegate

        var statuses: [String] = []
        let result = try await service.startNFCScan(from: UIViewController()) { status in
            statuses.append(Self.statusLabel(status))
        }

        #expect(statuses == ["initiating", "scanning", "uploading", "finished"])
        #expect(verifyCalls.count == 1)
        #expect(verifyCalls[0].0 == "proc-123")
        #expect(verifyCalls[0].1 == "PASSPORT")
        #expect(verifyCalls[0].2 == "session-happy-1")
        #expect(verifyCalls[0].3 == "CZE")
        #expect(delegate.states.count == 1)
        if case .processing(.documentUpload) = result.state {
            // expected
        } else {
            Issue.record("Expected .processing(.documentUpload)")
        }
    }

    @Test
    func `recovers on FAILED then ACCEPTED with two verify and two status calls`() async throws {
        let adapter = MockNFCScanningAdapter()
        adapter.runHandler = { _, _, _, _ in
            .success(NFCScanAdapterSuccess(sessionId: "session-retry-1", country: "CZE"))
        }
        var verifySessionIds: [String] = []
        var statusAttempt = 0
        let service = try makeService(
            adapter: adapter,
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, sessionId, _ in
                    verifySessionIds.append(sessionId)
                },
                fetchDocumentsStatus: { _ in
                    statusAttempt += 1
                    if statusAttempt == 1 {
                        return [Document(filename: nil, id: "d-1", type: "PASSPORT", side: .front, status: .failed, errors: nil)]
                    }
                    return [Document(filename: nil, id: "d-2", type: "PASSPORT", side: .front, status: .accepted, errors: nil)]
                }
            )
        )
        let delegate = RecordingVerificationDelegate()
        service.delegate = delegate

        let result = try await service.startNFCScan(from: UIViewController())
        #expect(verifySessionIds == ["session-retry-1", "session-retry-1"])
        #expect(statusAttempt == 2)
        #expect(delegate.states.count == 1)
        if case .processing(.documentUpload) = result.state {
            // expected
        } else {
            Issue.record("Expected .processing(.documentUpload)")
        }
    }

    @Test
    func `stops retrying after 3 total verify attempts and 2 status checks when status remains FAILED`() async throws {
        var verifyCount = 0
        var statusCount = 0
        let service = try makeService(
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in verifyCount += 1 },
                fetchDocumentsStatus: { _ in
                    statusCount += 1
                    return [Document(filename: nil, id: "d-fail", type: "PASSPORT", side: .front, status: .failed, errors: nil)]
                }
            )
        )

        let result = try await service.startNFCScan(from: UIViewController())
        #expect(verifyCount == 3)
        #expect(statusCount == 2)
        if case .processing(.documentUpload) = result.state {
            // expected
        } else {
            Issue.record("Expected .processing(.documentUpload)")
        }
    }

    @Test
    func `does not retry verify when document status is REJECTED`() async throws {
        var verifyCount = 0
        let service = try makeService(
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in verifyCount += 1 },
                fetchDocumentsStatus: { _ in
                    [Document(filename: nil, id: "d-rej", type: "PASSPORT", side: .front, status: .rejected, errors: ["READID_ERROR"])]
                }
            )
        )

        _ = try await service.startNFCScan(from: UIViewController())
        #expect(verifyCount == 1)
    }

    @Test
    func `does not retry verify on HTTP error and throws confirmationUploadFailed`() async throws {
        var verifyCount = 0
        let backendError = WDOVerificationService.Fail(WPNError(reason: .network_generic))
        let service = try makeService(
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in
                    verifyCount += 1
                    throw backendError
                }
            )
        )

        do {
            _ = try await service.startNFCScan(from: UIViewController())
            Issue.record("Expected confirmationUploadFailed")
        } catch let error as WDONFCScanError {
            #expect(error.reason == .confirmationUploadFailed)
            #expect(error.originalError as? WDOVerificationService.Fail === backendError)
            #expect(verifyCount == 1)
        }
    }

    @Test
    func `callback overload delivers success and failure results`() async throws {
        let successService = try makeService(
            backend: MockNFCScanBackend(
                initAttributes: { Self.validAttributes },
                verifyDocument: { _, _, _, _ in },
                fetchDocumentsStatus: { _ in
                    [Document(filename: nil, id: "doc-1", type: "PASSPORT", side: .front, status: .accepted, errors: nil)]
                }
            )
        )
        var succeeded = false
        let successTask = successService.startNFCScan(from: UIViewController()) { result in
            result.onSuccess {
                if case .processing(.documentUpload) = $0.state { succeeded = true }
            }
        }
        await successTask.value
        #expect(succeeded)

        let failService = try makeService(state: .presenceCheck)
        var receivedReason: WDONFCScanError.Reason?
        let failTask = failService.startNFCScan(from: UIViewController()) { result in
            result.onError { receivedReason = $0.reason }
        }
        await failTask.value
        #expect(receivedReason == .invalidState)

        // Programmatic task cancellation reports `.cancelled` (distinct from `.userCancelled`)
        let cancelService = try makeService(
            backend: MockNFCScanBackend(initAttributes: {
                withUnsafeCurrentTask { $0?.cancel() }
                throw WPNError(reason: .canceled)
            })
        )
        var cancelReason: WDONFCScanError.Reason?
        let cancelTask = cancelService.startNFCScan(from: UIViewController()) { result in
            result.onError { cancelReason = $0.reason }
        }
        await cancelTask.value
        #expect(cancelReason == .cancelled)
    }

    private static func statusLabel(_ status: WDONFCScanStatus) -> String {
        switch status {
        case .initiating: return "initiating"
        case .scanning: return "scanning"
        case .uploading: return "uploading"
        case .finished: return "finished"
        case .userCancel: return "userCancel"
        case .error(let err): return "error:\(err.reason)"
        }
    }
}

@MainActor
struct ReadIDEnumParityTests {

    private func expectBijection<WDO: CaseIterable, Vendor: CaseIterable & Hashable>(
        _ wdoType: WDO.Type,
        _ vendorType: Vendor.Type,
        map: (WDO) -> Vendor
    ) {
        let mapped = WDO.allCases.map(map)
        #expect(mapped.count == Set(mapped).count, "Duplicate vendor mappings in \(WDO.self)")
        #expect(Set(mapped) == Set(Vendor.allCases), "1:1 mismatch between \(WDO.self) and \(Vendor.self)")
    }

    @Test
    func `CaseIterable ReadID enums map 1 to 1 with WDO wrappers`() {
        expectBijection(WDONFCScanConfiguration.ScreenOrientation.self, ScreenOrientation.self, map: ReadIDNFCScanningAdapter.mapScreenOrientation)
        expectBijection(WDONFCScanConfiguration.AccessControlOption.self, AccessControlOption.self, map: ReadIDNFCScanningAdapter.mapAccessControlOption)
        expectBijection(WDONFCScanConfiguration.ExtendedLengthAPDUPreference.self, ExtendedLengthAPDUPreference.self, map: ReadIDNFCScanningAdapter.mapExtendedLengthAPDU)
        expectBijection(WDONFCScanConfiguration.ManualInputMode.self, ManualInputMode.self, map: ReadIDNFCScanningAdapter.mapManualInputMode)
        expectBijection(WDONFCScanConfiguration.DocumentType.self, DocumentType.self, map: ReadIDNFCScanningAdapter.mapDocumentType)
        expectBijection(WDONFCScanConfiguration.DataGroup.self, DataGroup.self, map: ReadIDNFCScanningAdapter.mapDataGroup)
        expectBijection(WDONFCScanConfiguration.NFCResultDataMode.self, NFCResultDataMode.self, map: ReadIDNFCScanningAdapter.mapNFCResultDataMode)
        expectBijection(WDONFCScanConfiguration.VIZResultDataMode.self, VIZResultDataMode.self, map: ReadIDNFCScanningAdapter.mapVIZResultDataMode)
    }

    @Test
    func `non-CaseIterable ReadID enums map uniquely and exhaustively`() {
        let dateFormats = WDONFCScanConfiguration.DateFormat.allCases
        #expect(Set(dateFormats.map(ReadIDNFCScanningAdapter.mapDateFormat)).count == dateFormats.count)
        for value in dateFormats {
            let reverse: WDONFCScanConfiguration.DateFormat?
            switch ReadIDNFCScanningAdapter.mapDateFormat(value) {
            case .DDMMYY: reverse = .ddmmyy
            case .MMDDYY: reverse = .mmddyy
            case .YYMMDD: reverse = .yymmdd
            @unknown default: reverse = nil
            }
            #expect(reverse == value)
        }

        let dateSeparators = WDONFCScanConfiguration.DateSeparator.allCases
        #expect(Set(dateSeparators.map(ReadIDNFCScanningAdapter.mapDateSeparator)).count == dateSeparators.count)
        for value in dateSeparators {
            let reverse: WDONFCScanConfiguration.DateSeparator?
            switch ReadIDNFCScanningAdapter.mapDateSeparator(value) {
            case .hyphens: reverse = .hyphens
            case .strokes: reverse = .strokes
            case .dots: reverse = .dots
            case .spaces: reverse = .spaces
            @unknown default: reverse = nil
            }
            #expect(reverse == value)
        }

        let imageKeys = WDONFCScanConfiguration.UIResources.ImageKey.allCases
        #expect(Set(imageKeys.map(ReadIDNFCScanningAdapter.mapImageKey)).count == imageKeys.count)
        for key in imageKeys {
            let reverse: WDONFCScanConfiguration.UIResources.ImageKey?
            switch ReadIDNFCScanningAdapter.mapImageKey(key) {
            case .headerImage: reverse = .headerImage
            case .torchButtonOn: reverse = .torchButtonOn
            case .torchButtonOnPressed: reverse = .torchButtonOnPressed
            case .torchButtonOff: reverse = .torchButtonOff
            case .torchButtonOffPressed: reverse = .torchButtonOffPressed
            case .manualInputButton: reverse = .manualInputButton
            case .manualInputButtonPressed: reverse = .manualInputButtonPressed
            case .replayButton: reverse = .replayButton
            case .documentFaceImage: reverse = .documentFaceImage
            case .nfcIcon: reverse = .nfcIcon
            case .euFlagImage: reverse = .euFlagImage
            case .qrCodeImage: reverse = .qrCodeImage
            case .barcodeImage: reverse = .barcodeImage
            case .globeSymbolImage: reverse = .globeSymbolImage
            case .nfcSymbolImage: reverse = .nfcSymbolImage
            case .helpIcon: reverse = .helpIcon
            case .tableImage: reverse = .tableImage
            case .readidCameraIcon: reverse = .cameraIcon
            @unknown default: reverse = nil
            }
            #expect(reverse == key)
        }

        let colorKeys = WDONFCScanConfiguration.UIResources.ColorKey.allCases
        #expect(Set(colorKeys.map(ReadIDNFCScanningAdapter.mapColorKey)).count == colorKeys.count)
        for key in colorKeys {
            let reverse: WDONFCScanConfiguration.UIResources.ColorKey?
            switch ReadIDNFCScanningAdapter.mapColorKey(key) {
            case .textColor: reverse = .textColor
            case .backgroundColor: reverse = .backgroundColor
            case .primaryButtonColor: reverse = .primaryButtonColor
            case .primaryButtonPressedColor: reverse = .primaryButtonPressedColor
            case .primaryButtonDisabledColor: reverse = .primaryButtonDisabledColor
            case .primaryButtonTextColor: reverse = .primaryButtonTextColor
            case .primaryButtonPressedTextColor: reverse = .primaryButtonPressedTextColor
            case .primaryButtonDisabledTextColor: reverse = .primaryButtonDisabledTextColor
            case .primaryButtonBorderColor: reverse = .primaryButtonBorderColor
            case .primaryButtonPressedBorderColor: reverse = .primaryButtonPressedBorderColor
            case .primaryButtonDisabledBorderColor: reverse = .primaryButtonDisabledBorderColor
            case .vizWireFrameColor: reverse = .vizWireFrameColor
            case .sectionHeaderBackgroundColor: reverse = nil // Deprecated in ReadID_UI, intentionally unwrapped
            case .sectionHeaderTextColor: reverse = .sectionHeaderTextColor
            case .iconButtonColor: reverse = .iconButtonColor
            case .iconButtonPressedColor: reverse = .iconButtonPressedColor
            case .iconButtonDisabledColor: reverse = .iconButtonDisabledColor
            case .tabTextColor: reverse = .tabTextColor
            case .tabSelectedTextColor: reverse = .tabSelectedTextColor
            case .tabSelectedColor: reverse = .tabSelectedColor
            case .tabBackgroundColor: reverse = .tabBackgroundColor
            case .errorColor: reverse = .errorColor
            case .warningColor: reverse = .warningColor
            case .successColor: reverse = .successColor
            case .secondaryButtonColor: reverse = .secondaryButtonColor
            case .secondaryButtonPressedColor: reverse = .secondaryButtonPressedColor
            case .secondaryButtonDisabledColor: reverse = .secondaryButtonDisabledColor
            case .secondaryButtonTextColor: reverse = .secondaryButtonTextColor
            case .secondaryButtonPressedTextColor: reverse = .secondaryButtonPressedTextColor
            case .secondaryButtonDisabledTextColor: reverse = .secondaryButtonDisabledTextColor
            case .secondaryButtonBorderColor: reverse = .secondaryButtonBorderColor
            case .secondaryButtonPressedBorderColor: reverse = .secondaryButtonPressedBorderColor
            case .secondaryButtonDisabledBorderColor: reverse = .secondaryButtonDisabledBorderColor
            case .statusTextColor: reverse = .statusTextColor
            case .statusBackgroundColor: reverse = .statusBackgroundColor
            case .carouselIndicatorSelectedColor: reverse = .carouselIndicatorSelectedColor
            case .carouselIndicatorColor: reverse = .carouselIndicatorColor
            case .rowSeparatorColor: reverse = .rowSeparatorColor
            case .rowBackgroundColor: reverse = .rowBackgroundColor
            case .rowLabelTextColor: reverse = .rowLabelTextColor
            case .loadingColor: reverse = .loadingColor
            case .passportColor: reverse = .passportColor
            case .passportSymbolColor: reverse = .passportSymbolColor
            case .passportInnerPageColor: reverse = .passportInnerPageColor
            case .passportInnerPageContentColor: reverse = .passportInnerPageContentColor
            case .passportThicknessColor: reverse = .passportThicknessColor
            case .passportInnerPageThicknessColor: reverse = .passportInnerPageThicknessColor
            case .titleTextColor: reverse = .titleTextColor
            case .nfcTouchPointColor: reverse = .nfcTouchPointColor
            case .placeholderTextColor: reverse = .placeholderTextColor
            case .inputFieldBorderColor: reverse = .inputFieldBorderColor
            case .microcopyTextColor: reverse = .microcopyTextColor
            case .vizScanNavigationBarColor: reverse = .vizScanNavigationBarColor
            case .vizDarkOverlayColor: reverse = .vizDarkOverlayColor
            case .vizCaptureBackButtonColor: reverse = .vizCaptureBackButtonColor
            case .animationBackgroundColor: reverse = .animationBackgroundColor
            case .replayButtonBackgroundColor: reverse = .replayButtonBackgroundColor
            case .replayButtonContentColor: reverse = .replayButtonContentColor
            case .idColor: reverse = .idColor
            case .drivingLicenseColor: reverse = .drivingLicenseColor
            case .cnisIdColor: reverse = .cnisIdColor
            case .cnisIdThicknessColor: reverse = .cnisIdThicknessColor
            case .idContentColor: reverse = .idContentColor
            case .drivingLicenseContentColor: reverse = .drivingLicenseContentColor
            case .idThicknessColor: reverse = .idThicknessColor
            case .drivingLicenseThicknessColor: reverse = .drivingLicenseThicknessColor
            case .vizSuccessColor: reverse = .vizSuccessColor
            case .phoneThicknessColor: reverse = .phoneThicknessColor
            case .phoneColor: reverse = .phoneColor
            @unknown default: reverse = nil
            }
            #expect(reverse == key)
        }
    }
}
#endif
