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

import Foundation

/// Progress of the presence check reported via the `progressCallback` of `WDOVerificationService.startPresenceCheck`.
public enum WDOPresenceCheckStatus {
    /// Retrieving the verification token from the server.
    case retrievingToken
    /// Connecting to the liveness service.
    case starting
    /// Connected, the user can be scanned.
    case ready
    /// The scan is being processed.
    case processing(progress: Double, message: String)
    /// Confirming the finished presence check to the server.
    case uploadingConfirmation
    /// The presence check was successfully finished.
    case finished
    /// The user canceled the presence check.
    case userCancel
    /// The presence check failed.
    case error(WDOPresenceCheckError)
}

/// Error thrown from `WDOVerificationService.startPresenceCheck`.
public struct WDOPresenceCheckError: Error {

    /// Reason of the failure.
    public enum Reason: Equatable {
        /// The verification is not in the `presenceCheck` state, or the process changed meanwhile.
        case invalidState
        /// Another presence check is already running.
        case alreadyInProgress
        /// The server call that initializes the presence check failed.
        case tokenRetrievalFailed
        /// The server did not provide the verification token.
        case missingVerificationToken
        /// The streaming URL is not a valid `wss` URL.
        case invalidStreamingURL
        /// The user canceled the presence check.
        case userCancelled
        /// The server call that confirms the finished presence check failed.
        case confirmationUploadFailed
        /// The liveness library reported an error.
        case vendorError
    }

    /// Reason of the failure.
    public let reason: Reason
    /// Underlying error, if any.
    public let originalError: Error?

    init(reason: Reason, originalError: Error? = nil) {
        self.reason = reason
        self.originalError = originalError
    }
}

#endif
