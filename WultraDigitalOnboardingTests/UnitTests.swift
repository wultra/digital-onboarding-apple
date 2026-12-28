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

import Testing
import Foundation
@testable import WultraDigitalOnboarding

// MARK: - Scan Process Cache Tests

struct ScanProcessCacheTests {

    @Test
    func `scan process preserves server data through cache serialization`() throws {
        let process = WDOVerificationScanProcess(types: ["ID_CARD", "PASSPORT"])

        // Feed server data: ID_CARD with front (accepted) + back (rejected), PASSPORT with front (accepted)
        process.feed([
            Document(filename: "id_front.jpg", id: "srv-1", type: "ID_CARD", side: .front, status: .accepted, errors: nil),
            Document(filename: "id_back.jpg", id: "srv-2", type: "ID_CARD", side: .back, status: .rejected, errors: ["blur"]),
            Document(filename: "pp_front.jpg", id: "srv-3", type: "PASSPORT", side: .front, status: .accepted, errors: nil)
        ])

        // Serialize to v2 cache and deserialize
        let restored = try #require(WDOVerificationScanProcess(cacheData: try process.dataForCache()))

        // ID_CARD — two sides with correct server IDs and upload states
        let idCard = try #require(restored.documents.first { $0.type == "ID_CARD" })
        #expect(idCard.sides.count == 2)
        let idFront = try #require(idCard.sides.first { $0.type == .front })
        #expect(idFront.serverId == "srv-1")
        #expect(idFront.uploadState == .accepted)
        let idBack = try #require(idCard.sides.first { $0.type == .back })
        #expect(idBack.serverId == "srv-2")
        #expect(idBack.uploadState == .rejected)

        // PASSPORT — one side
        let passport = try #require(restored.documents.first { $0.type == "PASSPORT" })
        #expect(passport.sides.count == 1)
        let ppFront = try #require(passport.sides.first)
        #expect(ppFront.serverId == "srv-3")
        #expect(ppFront.uploadState == .accepted)
    }

    @Test
    func `v1 cache migrates to v2`() throws {
        let v1Cache = "v1:ID_CARD,PASSPORT"

        // v1 should parse correctly (no sides)
        let process = try #require(WDOVerificationScanProcess(cacheData: v1Cache))
        #expect(process.documents.count == 2)
        #expect(process.documents[0].type == "ID_CARD")
        #expect(process.documents[1].type == "PASSPORT")
        #expect(process.documents[0].sides.isEmpty)
        #expect(process.documents[1].sides.isEmpty)

        // re-encoding should produce v2 JSON
        let v2Cache = try process.dataForCache()
        #expect(v2Cache.contains("\"v\":2"))
        #expect(v2Cache.contains("ID_CARD"))
        #expect(v2Cache.contains("PASSPORT"))

        // v2 cache should round-trip correctly
        let restored = try #require(WDOVerificationScanProcess(cacheData: v2Cache))
        #expect(restored.documents.count == 2)
        #expect(restored.documents[0].type == "ID_CARD")
        #expect(restored.documents[1].type == "PASSPORT")
        #expect(restored.documents[0].sides.isEmpty)
        #expect(restored.documents[1].sides.isEmpty)
    }

    @Test
    func `invalid cache data returns nil`() {
        #expect(WDOVerificationScanProcess(cacheData: "garbage") == nil)
        #expect(WDOVerificationScanProcess(cacheData: "") == nil)
        #expect(WDOVerificationScanProcess(cacheData: "v99:ID_CARD") == nil)
        #expect(WDOVerificationScanProcess(cacheData: "{}") == nil)
    }

    @Test
    func `v2 cache with empty documents round trips`() throws {
        let process = WDOVerificationScanProcess(types: [])
        let cache = try process.dataForCache()
        let restored = try #require(WDOVerificationScanProcess(cacheData: cache))
        #expect(restored.documents.isEmpty)
    }
}

// MARK: - Scanned Document State Tests

struct ScannedDocumentStateTests {

    @Test
    func `upload state is notUploaded when no sides`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD"])
        let doc = process.documents[0]
        #expect(doc.uploadState == .notUploaded)
        #expect(doc.sides.isEmpty)
    }

    @Test
    func `upload state is accepted when all sides accepted`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD"])
        process.feed([
            Document(filename: "f.jpg", id: "1", type: "ID_CARD", side: .front, status: .accepted, errors: nil),
            Document(filename: "b.jpg", id: "2", type: "ID_CARD", side: .back, status: .accepted, errors: nil)
        ])
        #expect(process.documents[0].uploadState == .accepted)
    }

    @Test
    func `upload state is rejected when any side has errors`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD"])
        process.feed([
            Document(filename: "f.jpg", id: "1", type: "ID_CARD", side: .front, status: .accepted, errors: nil),
            Document(filename: "b.jpg", id: "2", type: "ID_CARD", side: .back, status: .rejected, errors: ["blur"])
        ])
        #expect(process.documents[0].uploadState == .rejected)
    }

    @Test
    func `nextDocumentToScan returns first non-accepted document`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD", "PASSPORT", "DRIVING_LICENSE"])

        // all not uploaded -> first is next
        #expect(process.nextDocumentToScan?.type == "ID_CARD")

        // accept ID_CARD
        process.feed([
            Document(filename: "f.jpg", id: "1", type: "ID_CARD", side: .front, status: .accepted, errors: nil)
        ])
        #expect(process.nextDocumentToScan?.type == "PASSPORT")

        // accept PASSPORT, reject DRIVING_LICENSE
        process.feed([
            Document(filename: "f.jpg", id: "2", type: "PASSPORT", side: .front, status: .accepted, errors: nil),
            Document(filename: "f.jpg", id: "3", type: "DRIVING_LICENSE", side: .front, status: .rejected, errors: ["blur"])
        ])
        // rejected is not accepted, so it should be next
        #expect(process.nextDocumentToScan?.type == "DRIVING_LICENSE")
    }

    @Test
    func `nextDocumentToScan is nil when all accepted`() {
        let process = WDOVerificationScanProcess(types: ["PASSPORT"])
        process.feed([
            Document(filename: "f.jpg", id: "1", type: "PASSPORT", side: .front, status: .accepted, errors: nil)
        ])
        #expect(process.nextDocumentToScan == nil)
    }

    @Test
    func `feed ignores documents with unknown types`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD"])
        process.feed([
            Document(filename: "f.jpg", id: "1", type: "UNKNOWN_DOC", side: .front, status: .accepted, errors: nil)
        ])
        // ID_CARD should remain untouched
        #expect(process.documents[0].sides.isEmpty)
        #expect(process.documents[0].uploadState == .notUploaded)
    }

    @Test
    func `feed groups multiple sides per document type`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD"])
        process.feed([
            Document(filename: "f.jpg", id: "1", type: "ID_CARD", side: .front, status: .accepted, errors: nil),
            Document(filename: "b.jpg", id: "2", type: "ID_CARD", side: .back, status: .accepted, errors: nil)
        ])
        #expect(process.documents[0].sides.count == 2)
        #expect(process.documents[0].sides[0].type == .front)
        #expect(process.documents[0].sides[1].type == .back)
    }
}

// MARK: - Document Payload Builder Tests

struct DocumentPayloadBuilderTests {

    private let sampleData = Data([0xFF, 0xD8, 0xFF, 0xE0]) // tiny "jpeg" header

    @Test
    func `build creates correct request structure`() {
        let file = WDODocumentFile(data: sampleData, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let request = DocumentPayloadBuilder.build(processId: "proc-123", files: [file])

        #expect(request.processId == "proc-123")
        #expect(request.resubmit == false)
        #expect(request.documents.count == 1)
        #expect(request.documents[0].type == "ID_CARD")
        #expect(request.documents[0].side == .front)
        #expect(request.documents[0].filename == "id_card_front.jpg")
        #expect(request.documents[0].originalDocumentId == nil)
    }

    @Test
    func `build sets resubmit when any file has originalDocumentId`() {
        let file1 = WDODocumentFile(data: sampleData, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let file2 = WDODocumentFile(data: sampleData, type: "ID_CARD", side: .back, originalDocumentId: "orig-1")
        let request = DocumentPayloadBuilder.build(processId: "p", files: [file1, file2])

        #expect(request.resubmit == true)
    }

    @Test
    func `build does not set resubmit when no originalDocumentId`() {
        let file1 = WDODocumentFile(data: sampleData, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let file2 = WDODocumentFile(data: sampleData, type: "ID_CARD", side: .back, originalDocumentId: nil)
        let request = DocumentPayloadBuilder.build(processId: "p", files: [file1, file2])

        #expect(request.resubmit == false)
    }

    @Test
    func `document data is base64 encoded in payload`() {
        let file = WDODocumentFile(data: sampleData, type: "PASSPORT", side: .front, originalDocumentId: nil)
        let request = DocumentPayloadBuilder.build(processId: "p", files: [file])

        #expect(request.documents[0].data == sampleData.base64EncodedString())
    }

    @Test
    func `filename follows type_side lowercase convention`() {
        let front = WDODocumentFile(data: sampleData, type: "DRIVING_LICENSE", side: .front, originalDocumentId: nil)
        let back = WDODocumentFile(data: sampleData, type: "DRIVING_LICENSE", side: .back, originalDocumentId: nil)

        let request = DocumentPayloadBuilder.build(processId: "p", files: [front, back])
        #expect(request.documents[0].filename == "driving_license_front.jpg")
        #expect(request.documents[1].filename == "driving_license_back.jpg")
    }
}

// MARK: - Document File Equality & Hashing Tests

struct DocumentFileEqualityTests {

    private let data1 = Data([0x01])
    private let data2 = Data([0x02])

    @Test
    func `documents with same type and side are equal regardless of data`() {
        let a = WDODocumentFile(data: data1, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let b = WDODocumentFile(data: data2, type: "ID_CARD", side: .front, originalDocumentId: "orig-1")
        #expect(a == b)
    }

    @Test
    func `documents with different sides are not equal`() {
        let a = WDODocumentFile(data: data1, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let b = WDODocumentFile(data: data1, type: "ID_CARD", side: .back, originalDocumentId: nil)
        #expect(a != b)
    }

    @Test
    func `documents with different types are not equal`() {
        let a = WDODocumentFile(data: data1, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let b = WDODocumentFile(data: data1, type: "PASSPORT", side: .front, originalDocumentId: nil)
        #expect(a != b)
    }

    @Test
    func `equal documents produce same hash`() {
        let a = WDODocumentFile(data: data1, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let b = WDODocumentFile(data: data2, type: "ID_CARD", side: .front, originalDocumentId: "x")
        #expect(a.hashValue == b.hashValue)
    }

    @Test
    func `set deduplicates documents by type and side`() {
        let a = WDODocumentFile(data: data1, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let b = WDODocumentFile(data: data2, type: "ID_CARD", side: .front, originalDocumentId: nil)
        let c = WDODocumentFile(data: data1, type: "ID_CARD", side: .back, originalDocumentId: nil)
        let set = Set([a, b, c])
        #expect(set.count == 2) // front + back
    }
}

// MARK: - Document Side Conversion Tests

struct DocumentSideConversionTests {

    @Test
    func `WDODocumentSide to API type round trips`() {
        #expect(WDODocumentSide.front.apiType == .front)
        #expect(WDODocumentSide.back.apiType == .back)
        #expect(WDODocumentSide.from(apiType: .front) == .front)
        #expect(WDODocumentSide.from(apiType: .back) == .back)
    }

    @Test
    func `DocumentSubmitFileSide raw values match server format`() {
        #expect(DocumentSubmitFileSide.front.rawValue == "FRONT")
        #expect(DocumentSubmitFileSide.back.rawValue == "BACK")
    }
}

// MARK: - Verification State Description Tests

struct VerificationStateDescriptionTests {

    @Test
    func `all states have non-empty descriptions`() {
        let states: [WDOVerificationState] = [
            .intro(consentRequired: true),
            .intro(consentRequired: false),
            .documentsToScanSelect,
            .scanDocument(WDOVerificationScanProcess(types: [])),
            .processing(.other),
            .processing(.documentUpload),
            .processing(.documentVerification),
            .processing(.documentAccepted),
            .processing(.documentsCrossVerification),
            .processing(.verifyingPresence),
            .processing(.clientVerification),
            .processing(.clientAccepted),
            .processing(.onboardingApproval),
            .presenceCheck,
            .otp(remainingAttempts: 3),
            .activationFinish,
            .failed,
            .endstate(.rejected, rejectReason: "fraud"),
            .endstate(.limitReached, rejectReason: nil),
            .endstate(.other, rejectReason: nil),
            .success
        ]

        for state in states {
            #expect(state.description.isEmpty == false, "Description should not be empty for \(state)")
            #expect(state.description.hasPrefix("WDOVerificationState"))
        }
    }

    @Test
    func `processing item descriptions are unique`() {
        let items: [WDOVerificationState.ProcessingItem] = [
            .other, .documentUpload, .documentVerification, .documentAccepted,
            .documentsCrossVerification, .verifyingPresence, .clientVerification,
            .clientAccepted, .onboardingApproval
        ]
        let descriptions = Set(items.map(\.description))
        #expect(descriptions.count == items.count, "Each processing item should have a unique description")
    }

    @Test
    func `endstate reason descriptions are unique`() {
        let reasons: [WDOVerificationState.EndstateReason] = [.rejected, .limitReached, .other]
        let descriptions = Set(reasons.map(\.description))
        #expect(descriptions.count == reasons.count)
    }
}

// MARK: - Processing Item Mapping Tests

struct ProcessingItemMappingTests {

    @Test
    func `all VerificationStatus reasons map to correct ProcessingItems`() {
        let mapping: [(VerificationStatus.Reason, WDOVerificationState.ProcessingItem)] = [
            (.unknown, .other),
            (.documentUpload, .documentUpload),
            (.documentVerification, .documentVerification),
            (.documentAccepted, .documentAccepted),
            (.documentsCrossVerification, .documentsCrossVerification),
            (.clientVerification, .clientVerification),
            (.clientAccepted, .clientAccepted),
            (.onboardingApproval, .onboardingApproval),
            (.verifyingPresence, .verifyingPresence)
        ]

        for (reason, expectedItem) in mapping {
            let result = WDOVerificationState.ProcessingItem.from(reason)
            #expect(result == expectedItem, "Reason \(reason) should map to \(expectedItem)")
        }
    }
}

// MARK: - VerificationStatus Translation Tests

struct VerificationStatusTranslationTests {

    private func makeResponse(
        phase: IdentityVerificationPhase?,
        status: IdentityVerificationStatus,
        consentRequired: Bool? = nil,
        rejectReason: String? = nil
    ) throws -> IdentityStatusResponse {
        var json: [String: Any] = [
            "processId": "test-proc",
            "processType": "onboarding",
            "identityVerificationStatus": status.rawValue
        ]
        if let phase { json["identityVerificationPhase"] = phase.rawValue }
        if let consentRequired { json["consentRequired"] = consentRequired }
        if let rejectReason { json["rejectReason"] = rejectReason }

        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(IdentityStatusResponse.self, from: data)
    }

    @Test
    func `notInitialized with no phase returns intro`() throws {
        let response = try makeResponse(phase: nil, status: .notInitialized, consentRequired: true)
        let result = try VerificationStatus.from(status: response)
        guard case .intro(let consentRequired) = result else {
            throw SimpleError("Expected intro, got \(result)")
        }
        #expect(consentRequired == true)
    }

    @Test
    func `notInitialized defaults to consent required`() throws {
        let response = try makeResponse(phase: nil, status: .notInitialized) // consentRequired nil
        let result = try VerificationStatus.from(status: response)
        guard case .intro(let consentRequired) = result else {
            throw SimpleError("Expected intro, got \(result)")
        }
        #expect(consentRequired == true) // default on native platforms
    }

    @Test
    func `documentUpload inProgress returns documentScan`() throws {
        let response = try makeResponse(phase: .documentUpload, status: .inProgress)
        let result = try VerificationStatus.from(status: response)
        guard case .documentScan = result else {
            throw SimpleError("Expected documentScan, got \(result)")
        }
    }

    @Test
    func `documentUpload verificationPending returns statusCheck documentVerification`() throws {
        let response = try makeResponse(phase: .documentUpload, status: .verificationPending)
        let result = try VerificationStatus.from(status: response)
        guard case .statusCheck(let reason) = result else {
            throw SimpleError("Expected statusCheck, got \(result)")
        }
        #expect(reason == .documentVerification)
    }

    @Test
    func `presenceCheck notInitialized returns presenceCheck`() throws {
        let response = try makeResponse(phase: .presenceCheck, status: .notInitialized)
        let result = try VerificationStatus.from(status: response)
        guard case .presenceCheck = result else {
            throw SimpleError("Expected presenceCheck, got \(result)")
        }
    }

    @Test
    func `otp verificationPending returns otp`() throws {
        let response = try makeResponse(phase: .otp, status: .verificationPending)
        let result = try VerificationStatus.from(status: response)
        guard case .otp = result else {
            throw SimpleError("Expected otp, got \(result)")
        }
    }

    @Test
    func `onboardingApproval inProgress returns statusCheck onboardingApproval`() throws {
        let response = try makeResponse(phase: .onboardingApproval, status: .inProgress)
        let result = try VerificationStatus.from(status: response)
        guard case .statusCheck(let reason) = result else {
            throw SimpleError("Expected statusCheck, got \(result)")
        }
        #expect(reason == .onboardingApproval)
    }

    @Test
    func `onboardingApproval rejected returns rejected`() throws {
        let response = try makeResponse(phase: .onboardingApproval, status: .rejected)
        let result = try VerificationStatus.from(status: response)
        guard case .rejected = result else {
            throw SimpleError("Expected rejected, got \(result)")
        }
    }

    @Test
    func `completed accepted returns success`() throws {
        let response = try makeResponse(phase: .completed, status: .accepted)
        let result = try VerificationStatus.from(status: response)
        guard case .success = result else {
            throw SimpleError("Expected success, got \(result)")
        }
    }

    @Test
    func `activationFinish returns activationFinish regardless of status`() throws {
        for status in [IdentityVerificationStatus.notInitialized, .inProgress, .accepted, .verificationPending] {
            let response = try makeResponse(phase: .activationFinish, status: status)
            let result = try VerificationStatus.from(status: response)
            guard case .activationFinish = result else {
                throw SimpleError("Expected activationFinish for status \(status), got \(result)")
            }
        }
    }

    @Test
    func `failed statuses return failed`() throws {
        let failedCases: [(IdentityVerificationPhase?, IdentityVerificationStatus)] = [
            (nil, .failed),
            (.documentUpload, .failed),
            (.documentVerification, .failed),
            (.documentVerificationFinal, .failed),
            (.clientEvaluation, .failed),
            (.presenceCheck, .failed),
            (.onboardingApproval, .failed),
            (.completed, .failed)
        ]
        for (phase, status) in failedCases {
            let response = try makeResponse(phase: phase, status: status)
            let result = try VerificationStatus.from(status: response)
            guard case .failed = result else {
                throw SimpleError("Expected failed for phase=\(String(describing: phase)), got \(result)")
            }
        }
    }

    @Test
    func `unknown phase-status combo throws`() throws {
        let response = try makeResponse(phase: .otp, status: .accepted)
        #expect(throws: (any Error).self) {
            _ = try VerificationStatus.from(status: response)
        }
    }
}

// MARK: - Document Action Mapping Tests

struct DocumentActionTests {

    @Test
    func `accepted status maps to proceed`() {
        let doc = Document(filename: "f.jpg", id: "1", type: "ID_CARD", side: .front, status: .accepted, errors: nil)
        #expect(doc.action == .proceed)
    }

    @Test
    func `rejected and failed status map to error`() {
        let rejected = Document(filename: "f.jpg", id: "1", type: "ID_CARD", side: .front, status: .rejected, errors: ["blur"])
        let failed = Document(filename: "f.jpg", id: "2", type: "ID_CARD", side: .front, status: .failed, errors: nil)
        #expect(rejected.action == .error)
        #expect(failed.action == .error)
    }

    @Test
    func `in-progress statuses map to wait`() {
        let waitStatuses: [DocumentStatus] = [.uploadInProgress, .inProgress, .verificationPending, .verificationInProgress]
        for status in waitStatuses {
            let doc = Document(filename: "f.jpg", id: "1", type: "ID_CARD", side: .front, status: status, errors: nil)
            #expect(doc.action == .wait, "Status \(status) should map to wait")
        }
    }
}

// MARK: - Result Extension Tests

struct ResultExtensionTests {

    @Test
    func `ok returns true for success`() {
        let result: Result<String, SimpleError> = .success("hello")
        #expect(result.ok == true)
        #expect(result.success == "hello")
        #expect(result.error == nil)
    }

    @Test
    func `ok returns false for failure`() {
        let result: Result<String, SimpleError> = .failure(SimpleError("fail"))
        #expect(result.ok == false)
        #expect(result.success == nil)
        #expect(result.error != nil)
    }

    @Test
    func `onSuccess callback fires only on success`() {
        var called = false
        let success: Result<Int, SimpleError> = .success(42)
        success.onSuccess { val in called = true; #expect(val == 42) }
        #expect(called)

        var calledOnError = false
        let failure: Result<Int, SimpleError> = .failure(SimpleError("x"))
        failure.onSuccess { _ in calledOnError = true }
        #expect(calledOnError == false)
    }

    @Test
    func `onError callback fires only on failure`() {
        var called = false
        let failure: Result<Int, SimpleError> = .failure(SimpleError("x"))
        failure.onError { _ in called = true }
        #expect(called)

        var calledOnSuccess = false
        let success: Result<Int, SimpleError> = .success(1)
        success.onError { _ in calledOnSuccess = true }
        #expect(calledOnSuccess == false)
    }

    @Test
    func `onSuccess and onError chain correctly`() {
        var successCalled = false
        var errorCalled = false

        let result: Result<String, SimpleError> = .success("ok")
        result
            .onSuccess { _ in successCalled = true }
            .onError { _ in errorCalled = true }

        #expect(successCalled)
        #expect(errorCalled == false)
    }
}

// MARK: - Codable Model Tests

struct CodableModelTests {

    @Test
    func `OnboardingStatus decodes all raw values`() throws {
        let cases: [(String, OnboardingStatus)] = [
            ("ACTIVATION_IN_PROGRESS", .activationInProgress),
            ("VERIFICATION_IN_PROGRESS", .verificationInProgress),
            ("FAILED", .failed),
            ("FINISHED", .finished)
        ]
        for (raw, expected) in cases {
            let data = try JSONEncoder().encode(raw)
            let decoded = try JSONDecoder().decode(OnboardingStatus.self, from: data)
            #expect(decoded == expected)
        }
    }

    @Test
    func `IdentityVerificationStatus decodes all raw values`() throws {
        let cases: [(String, IdentityVerificationStatus)] = [
            ("NOT_INITIALIZED", .notInitialized),
            ("VERIFICATION_PENDING", .verificationPending),
            ("IN_PROGRESS", .inProgress),
            ("ACCEPTED", .accepted),
            ("FAILED", .failed),
            ("REJECTED", .rejected)
        ]
        for (raw, expected) in cases {
            let data = try JSONEncoder().encode(raw)
            let decoded = try JSONDecoder().decode(IdentityVerificationStatus.self, from: data)
            #expect(decoded == expected)
        }
    }

    @Test
    func `IdentityVerificationPhase decodes all raw values`() throws {
        let cases: [(String, IdentityVerificationPhase)] = [
            ("DOCUMENT_UPLOAD", .documentUpload),
            ("PRESENCE_CHECK", .presenceCheck),
            ("CLIENT_EVALUATION", .clientEvaluation),
            ("DOCUMENT_VERIFICATION", .documentVerification),
            ("DOCUMENT_VERIFICATION_FINAL", .documentVerificationFinal),
            ("ONBOARDING_APPROVAL", .onboardingApproval),
            ("ACTIVATION_FINISH", .activationFinish),
            ("OTP_VERIFICATION", .otp),
            ("COMPLETED", .completed)
        ]
        for (raw, expected) in cases {
            let data = try JSONEncoder().encode(raw)
            let decoded = try JSONDecoder().decode(IdentityVerificationPhase.self, from: data)
            #expect(decoded == expected)
        }
    }

    @Test
    func `DocumentStatus decodes all raw values`() throws {
        let cases: [(String, DocumentStatus)] = [
            ("ACCEPTED", .accepted),
            ("UPLOAD_IN_PROGRESS", .uploadInProgress),
            ("IN_PROGRESS", .inProgress),
            ("VERIFICATION_PENDING", .verificationPending),
            ("VERIFICATION_IN_PROGRESS", .verificationInProgress),
            ("REJECTED", .rejected),
            ("FAILED", .failed)
        ]
        for (raw, expected) in cases {
            let data = try JSONEncoder().encode(raw)
            let decoded = try JSONDecoder().decode(DocumentStatus.self, from: data)
            #expect(decoded == expected)
        }
    }

    @Test
    func `ConsentResponse encodes and decodes`() throws {
        for value in [ConsentResponse.approved, .declined, .notRequired] {
            let data = try JSONEncoder().encode(value)
            let decoded = try JSONDecoder().decode(ConsentResponse.self, from: data)
            #expect(decoded == value)
        }
    }

    @Test
    func `WDOConfigurationResponse round trips through JSON`() throws {
        let json = """
        {
            "enabled": true,
            "otpForIdentification": false,
            "otpForIdentityVerification": true,
            "useTemporaryActivation": true,
            "otpResendPeriodSeconds": 30,
            "documents": {
                "totalRequiredDocumentsCount": 2,
                "groups": [
                    {
                        "requiredDocumentsCount": 1,
                        "items": [
                            { "type": "ID_CARD", "sideCount": 2, "country": "CZE" },
                            { "type": "PASSPORT", "sideCount": 1, "country": null }
                        ]
                    }
                ]
            }
        }
        """.data(using: .utf8)!

        let config = try JSONDecoder().decode(WDOConfigurationResponse.self, from: json)
        #expect(config.enabled == true)
        #expect(config.otpForIdentification == false)
        #expect(config.otpForIdentityVerification == true)
        #expect(config.useTemporaryActivation == true)
        #expect(config.otpResendPeriodSeconds == 30)
        #expect(config.documents.totalRequiredDocumentsCount == 2)
        #expect(config.documents.groups.count == 1)
        #expect(config.documents.groups[0].requiredDocumentsCount == 1)
        #expect(config.documents.groups[0].items.count == 2)
        #expect(config.documents.groups[0].items[0].type == "ID_CARD")
        #expect(config.documents.groups[0].items[0].sideCount == 2)
        #expect(config.documents.groups[0].items[0].country == "CZE")
        #expect(config.documents.groups[0].items[1].type == "PASSPORT")
        #expect(config.documents.groups[0].items[1].sideCount == 1)
        #expect(config.documents.groups[0].items[1].country == nil)

        // round trip
        let reencoded = try JSONEncoder().encode(config)
        let redecoded = try JSONDecoder().decode(WDOConfigurationResponse.self, from: reencoded)
        #expect(redecoded.otpResendPeriodSeconds == 30)
        #expect(redecoded.documents.totalRequiredDocumentsCount == 2)
    }

    @Test
    func `WDOConfigurationResponse decodes without otp resend period for older backends`() throws {
        let json = """
        {
            "enabled": true,
            "otpForIdentification": false,
            "otpForIdentityVerification": true,
            "useTemporaryActivation": true,
            "documents": {
                "totalRequiredDocumentsCount": 1,
                "groups": [
                    {
                        "requiredDocumentsCount": 1,
                        "items": [
                            { "type": "ID_CARD", "sideCount": 2, "country": "CZE" }
                        ]
                    }
                ]
            }
        }
        """.data(using: .utf8)!

        let config = try JSONDecoder().decode(WDOConfigurationResponse.self, from: json)
        #expect(config.otpResendPeriodSeconds == nil)
        #expect(config.documents.totalRequiredDocumentsCount == 1)
    }

    @Test
    func `IdentityStatusResponse decodes without deprecated config`() throws {
        let json = """
        {
            "processId": "abc-123",
            "processType": "onboarding",
            "identityVerificationStatus": "IN_PROGRESS",
            "identityVerificationPhase": "DOCUMENT_UPLOAD",
            "consentRequired": false
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(IdentityStatusResponse.self, from: json)
        #expect(response.processId == "abc-123")
        #expect(response.processType == "onboarding")
        #expect(response.status == .inProgress)
        #expect(response.phase == .documentUpload)
        #expect(response.consentRequired == false)
        #expect(response.rejectReason == nil)
    }

    @Test
    func `IdentityStatusResponse ignores deprecated config when present`() throws {
        let json = """
        {
            "processId": "abc-123",
            "processType": "onboarding",
            "identityVerificationStatus": "IN_PROGRESS",
            "identityVerificationPhase": "DOCUMENT_UPLOAD",
            "consentRequired": false,
            "config": { "otpResendPeriodSeconds": 60 }
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(IdentityStatusResponse.self, from: json)
        #expect(response.processId == "abc-123")
        #expect(response.processType == "onboarding")
        #expect(response.status == .inProgress)
        #expect(response.phase == .documentUpload)
        #expect(response.consentRequired == false)
        #expect(response.rejectReason == nil)
    }

    @Test
    func `DocumentSubmitRequest encodes to JSON`() throws {
        let request = DocumentSubmitRequest(
            processId: "p-1",
            resubmit: true,
            documents: [
                DocumentSubmitFile(filename: "id_card_front.jpg", type: "ID_CARD", side: .front, originalDocumentId: "orig-1", data: "base64data")
            ]
        )
        let data = try JSONEncoder().encode(request)
        let dict = try JSONSerialization.jsonObject(with: data) as! [String: Any]

        #expect(dict["processId"] as? String == "p-1")
        #expect(dict["resubmit"] as? Bool == true)
        let docs = dict["documents"] as! [[String: Any]]
        #expect(docs.count == 1)
        #expect(docs[0]["filename"] as? String == "id_card_front.jpg")
        #expect(docs[0]["side"] as? String == "FRONT")
        #expect(docs[0]["originalDocumentId"] as? String == "orig-1")
    }

    @Test
    func `SDKInitResponseAttributes extracts first string property`() throws {
        let json = """
        { "attributes": { "someUnknownKey": "token-value-123" } }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(SDKInitResponse.self, from: json)
        #expect(response.attributes.responseToken == "token-value-123")
    }

    @Test
    func `SDKInitResponseAttributes returns nil when no string properties`() throws {
        let json = """
        { "attributes": { "numericKey": 42 } }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(SDKInitResponse.self, from: json)
        #expect(response.attributes.responseToken == nil)
    }

    @Test
    func `PresenceCheckInitResponse decodes session attributes`() throws {
        let json = """
        { "sessionAttributes": { "token": "abc", "nested": { "key": "val" }, "count": 5 } }
        """.data(using: .utf8)!

        let response = try JSONDecoder().decode(PresenceCheckInitResponse.self, from: json)
        #expect(response.attributes["token"] as? String == "abc")
        #expect((response.attributes["nested"] as? [String: Any])?["key"] as? String == "val")
        #expect(response.attributes["count"] as? Int == 5)
    }
}

// MARK: - Logger Tests

struct LoggerTests {

    @Test
    func `log level minimum verbose mapping`() {
        // Each log level has a required minimum verbose level
        // error < warning < info < debug
        WDOLogger.verboseLevel = .errors
        // We can't directly test private log method, but we can verify the enum relationships
        #expect(WDOLogger.VerboseLevel.off.rawValue == 0)
        #expect(WDOLogger.VerboseLevel.errors.rawValue == 1)
        #expect(WDOLogger.VerboseLevel.warnings.rawValue == 2)
        #expect(WDOLogger.VerboseLevel.info.rawValue == 3)
        #expect(WDOLogger.VerboseLevel.debug.rawValue == 4)
    }
}

// MARK: - WDODocumentFile Initializer Tests

struct DocumentFileInitTests {

    @Test
    func `convenience init with type and side`() {
        let data = Data([0x01, 0x02])
        let file = WDODocumentFile(data: data, type: "PASSPORT", side: .front, originalDocumentId: "orig-1", dataSignature: "sig")

        #expect(file.data == data)
        #expect(file.type == "PASSPORT")
        #expect(file.side == .front)
        #expect(file.originalDocumentId == "orig-1")
        #expect(file.dataSignature == "sig")
    }

    @Test
    func `convenience init with scanned document extracts originalDocumentId from matching side`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD"])
        process.feed([
            Document(filename: "f.jpg", id: "server-id-front", type: "ID_CARD", side: .front, status: .rejected, errors: ["blur"]),
            Document(filename: "b.jpg", id: "server-id-back", type: "ID_CARD", side: .back, status: .accepted, errors: nil)
        ])

        let scannedDoc = process.documents[0]
        let frontFile = WDODocumentFile(scannedDocument: scannedDoc, data: Data([0x01]), side: .front)
        let backFile = WDODocumentFile(scannedDocument: scannedDoc, data: Data([0x01]), side: .back)

        #expect(frontFile.originalDocumentId == "server-id-front")
        #expect(backFile.originalDocumentId == "server-id-back")
        #expect(frontFile.type == "ID_CARD")
    }

    @Test
    func `convenience init with scanned document returns nil originalDocumentId for missing side`() {
        let process = WDOVerificationScanProcess(types: ["PASSPORT"])
        // only front uploaded
        process.feed([
            Document(filename: "f.jpg", id: "srv-1", type: "PASSPORT", side: .front, status: .accepted, errors: nil)
        ])

        let scannedDoc = process.documents[0]
        let backFile = WDODocumentFile(scannedDocument: scannedDoc, data: Data([0x01]), side: .back)
        #expect(backFile.originalDocumentId == nil)
    }

    @Test
    func `createFileForUpload on scanned document`() {
        let process = WDOVerificationScanProcess(types: ["ID_CARD"])
        process.feed([
            Document(filename: "f.jpg", id: "srv-1", type: "ID_CARD", side: .front, status: .rejected, errors: ["blur"])
        ])

        let scannedDoc = process.documents[0]
        let file = scannedDoc.createFileForUpload(side: .front, data: Data([0xFF]))

        #expect(file.type == "ID_CARD")
        #expect(file.side == .front)
        #expect(file.originalDocumentId == "srv-1")
        #expect(file.data == Data([0xFF]))
    }
}

// MARK: - Configuration getDocumentsToScan Tests (from IntegrationTests extension)

struct ConfigurationDocumentSelectionTests {

    @Test
    func `selects required count from each group`() throws {
        let json = """
        {
            "enabled": true,
            "otpForIdentification": false,
            "otpForIdentityVerification": false,
            "useTemporaryActivation": false,
            "otpResendPeriodSeconds": 30,
            "documents": {
                "totalRequiredDocumentsCount": 2,
                "groups": [
                    {
                        "requiredDocumentsCount": 1,
                        "items": [
                            { "type": "ID_CARD", "sideCount": 2, "country": "CZE" },
                            { "type": "PASSPORT", "sideCount": 1, "country": null }
                        ]
                    },
                    {
                        "requiredDocumentsCount": 1,
                        "items": [
                            { "type": "DRIVING_LICENSE", "sideCount": 2, "country": null }
                        ]
                    }
                ]
            }
        }
        """.data(using: .utf8)!

        let config = try JSONDecoder().decode(WDOConfigurationResponse.self, from: json)
        let selected = config.getDocumentsToScan()

        #expect(selected.count == 2)
        // first from group 1 (ID_CARD), first from group 2 (DRIVING_LICENSE)
        #expect(selected[0].type == "ID_CARD")
        #expect(selected[1].type == "DRIVING_LICENSE")
    }

    @Test
    func `fills from remaining when groups dont cover total`() throws {
        let json = """
        {
            "enabled": true,
            "otpForIdentification": false,
            "otpForIdentityVerification": false,
            "useTemporaryActivation": false,
            "otpResendPeriodSeconds": 30,
            "documents": {
                "totalRequiredDocumentsCount": 3,
                "groups": [
                    {
                        "requiredDocumentsCount": 1,
                        "items": [
                            { "type": "ID_CARD", "sideCount": 2, "country": null },
                            { "type": "PASSPORT", "sideCount": 1, "country": null }
                        ]
                    }
                ]
            }
        }
        """.data(using: .utf8)!

        let config = try JSONDecoder().decode(WDOConfigurationResponse.self, from: json)
        let selected = config.getDocumentsToScan()

        // 1 required from group = ID_CARD, then fill: PASSPORT (skip ID_CARD dup)
        // total still < 3 but no more unique docs available
        #expect(selected.count == 2)
        #expect(selected.contains { $0.type == "ID_CARD" })
        #expect(selected.contains { $0.type == "PASSPORT" })
    }
}

// MARK: - CancellableAsyncOperation Tests

@MainActor
struct CancellableAsyncOperationTests {

    @Test
    func `start runs on main thread and returns delivered value`() async throws {
        var ranOnMainThread = false
        let value: Int = try await CancellableAsyncOperation.run { done in
            MainActor.assertIsolated()
            ranOnMainThread = Thread.isMainThread
            done(42)
            return nil
        }
        #expect(ranOnMainThread)
        #expect(value == 42)
    }

    @Test
    func `task cancellation cancels operation and ignores late completion`() async throws {
        let operation = BlockOperation {}
        var savedDone: ((Int) -> Void)?
        var startedContinuation: CheckedContinuation<Void, Never>?

        let task = Task { @MainActor in
            try await CancellableAsyncOperation.run { (done: @escaping (Int) -> Void) in
                savedDone = done
                startedContinuation?.resume()
                startedContinuation = nil
                return operation
            }
        }

        await withCheckedContinuation { continuation in
            if savedDone != nil {
                continuation.resume()
            } else {
                startedContinuation = continuation
            }
        }
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            #expect(operation.isCancelled)
        }

        // Late completion after cancellation must be a safe no-op.
        savedDone?(99)
    }

    @Test
    func `pre-cancelled task throws CancellationError without calling start`() async throws {
        var startCalled = false
        let task = Task { @MainActor in
            try await CancellableAsyncOperation.run { (done: @escaping (Int) -> Void) in
                startCalled = true
                done(1)
                return nil
            }
        }
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            #expect(!startCalled)
        }
    }

    @Test
    func `runResult unwraps success and throws failure`() async throws {
        let ok: String = try await CancellableAsyncOperation.runResult { (done: @escaping (Result<String, SimpleError>) -> Void) in
            done(.success("ok"))
            return nil
        }
        #expect(ok == "ok")

        do {
            let _: String = try await CancellableAsyncOperation.runResult { (done: @escaping (Result<String, SimpleError>) -> Void) in
                done(.failure(SimpleError("boom")))
                return nil
            }
            Issue.record("Expected SimpleError")
        } catch let error as SimpleError {
            #expect(error.localizedDescription == "boom")
        }
    }
}

// MARK: - VerificationFlowState Tests

struct VerificationFlowStateTests {

    private func makeStatus(processId: String) -> IdentityStatusResponse {
        IdentityStatusResponse(
            processId: processId,
            processType: "onboarding",
            rejectReason: nil,
            status: .inProgress,
            phase: .presenceCheck,
            consentRequired: false
        )
    }

    @Test
    func `overlapping status updates on the same process both succeed`() throws {
        let flow = VerificationFlowState()
        let status = makeStatus(processId: "proc-1")
        let initial = try #require(flow.updateStatus(status))

        // Two overlapping status() calls capture snapshots before either publishes state
        let callA = flow.snapshot
        let callB = flow.snapshot

        let snapA = try #require(flow.updateStatus(status, ifProcessCurrent: callA))
        #expect(flow.updateState(.processing(.verifyingPresence), ifProcessCurrent: snapA))

        let snapB = try #require(flow.updateStatus(status, ifProcessCurrent: callB))
        #expect(flow.updateState(.presenceCheck, ifProcessCurrent: snapB))
        #expect(flow.isProcessCurrent(initial))
    }

    @Test
    func `reset and process switch invalidate in-flight status snapshots`() throws {
        let flow = VerificationFlowState()
        let status1 = makeStatus(processId: "proc-1")
        let snap1 = try #require(flow.updateStatus(status1))

        // Restart/cancel resets the process generation
        #expect(flow.reset(for: "proc-1", clearStatus: false))
        #expect(!flow.isProcessCurrent(snap1))
        #expect(flow.updateStatus(status1, ifProcessCurrent: snap1) == nil)
        #expect(!flow.updateState(.presenceCheck, ifProcessCurrent: snap1))

        // Switching to a different processId also invalidates prior process snapshots
        let snap2 = try #require(flow.updateStatus(status1))
        _ = flow.updateStatus(makeStatus(processId: "proc-2"))
        #expect(!flow.isProcessCurrent(snap2))
        #expect(!flow.updateState(.presenceCheck, ifProcessCurrent: snap2))
    }
}
