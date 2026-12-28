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

/// Error thrown by `WDOVerificationService.startNFCScan(...)`.
public struct WDONFCScanError: Error {

    /// Categorized reason for the NFC scanning failure.
    public enum Reason: Equatable, Sendable {
        /// The verification service is not in the `.scanDocument` state, or the process changed mid-flow.
        case invalidState
        /// Another integrated verification flow is already in progress on this service instance.
        case alreadyInProgress
        /// No document is currently pending scan in the active scan process.
        case missingDocumentToScan
        /// The current device does not support internal NFC reading.
        case nfcNotSupported
        /// Retrieving NFC SDK credentials from the backend failed.
        case tokenRetrievalFailed
        /// The backend response did not include all required NFC session attributes.
        case missingSessionAttributes
        /// The supplied NFC scan configuration or presentation setup is invalid.
        case invalidConfiguration
        /// The user cancelled or navigated back out of the NFC scanning flow.
        case userCancelled
        /// The NFC scan task was cancelled programmatically. The scanner UI may remain on screen until dismissed by the user.
        case cancelled
        /// Camera permission was denied when capturing the document's access control key (MRZ/CAN).
        case cameraPermissionDenied
        /// The scanned document does not contain an NFC chip.
        case noChip
        /// The scanned document does not match the expected document type.
        case wrongDocumentType
        /// The document type is not supported for NFC scanning.
        case unsupportedDocument
        /// NFC access control (BAC/PACE) authentication with the document chip failed.
        case nfcAccessControlError
        /// The NFC scanning session expired before completion.
        case sessionExpired
        /// The NFC scanning service rejected the request due to rate limiting.
        case tooManyRequests
        /// Submitting the confirmation or retrieving its status failed. Call `status()` before retrying.
        case confirmationUploadFailed
        /// An underlying NFC scanning SDK error occurred.
        case vendorError
    }

    /// Categorized reason for this error.
    public let reason: Reason

    /// Underlying error that caused this failure, when available.
    public let originalError: Error?

    /// Creates a new NFC scan error.
    ///
    /// - Parameters:
    ///   - reason: Categorized reason for the failure.
    ///   - originalError: Optional underlying error.
    public init(reason: Reason, originalError: Error? = nil) {
        self.reason = reason
        self.originalError = originalError
    }
}
#endif
