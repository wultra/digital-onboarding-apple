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
import Foundation
import WultraPowerAuthNetworking

/// Backend operations required by the integrated NFC scan flow.
@MainActor
internal protocol NFCScanBackend {
    func initAttributes(processId: String) async throws -> [String: String]
    func verifyDocument(_ request: DocumentVerifyRequest) async throws
    func fetchDocumentsStatus(processId: String) async throws -> [Document]
}

/// Default `NFCScanBackend` delegating to `WDOVerificationService` with task-cancellation support.
@MainActor
internal struct DefaultNFCScanBackend: NFCScanBackend {
    
    weak var service: WDOVerificationService?

    func initAttributes(processId: String) async throws -> [String: String] {
        guard let service else { throw WPNError(reason: .unknown) }
        return try await CancellableAsyncOperation.runResult { completion in
            service.api.identityVerification.initScanSDKAttributes(processId: processId, challenge: "", completion: completion)
        }.values
    }

    func verifyDocument(_ request: DocumentVerifyRequest) async throws {
        guard let service else { throw WPNError(reason: .unknown) }
        try await CancellableAsyncOperation.runResult { completion in
            service.api.identityVerification.verifyDocument(data: request, completion: completion)
        }
    }

    func fetchDocumentsStatus(processId: String) async throws -> [Document] {
        guard let service else { throw WPNError(reason: .unknown) }
        return try await CancellableAsyncOperation.runResult { completion in
            service.api.identityVerification.documentsStatus(processId: processId, completion: completion)
        }.documents
    }
}
#endif
