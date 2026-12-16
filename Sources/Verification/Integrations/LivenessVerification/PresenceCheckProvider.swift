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

/// Event reported by the liveness library.
enum PresenceCheckEvent {
    case connecting
    case connected
    case processing(progress: Double, message: String)
    case success
    case failure(feedbackCodes: [String])
    case canceled
    case error(Error)
}

/// Running liveness session that can be canceled.
@MainActor
protocol PresenceCheckSession: AnyObject {
    func cancel()
}

/// Abstraction of the liveness library, so no vendor types are used in the flow (and the flow is testable).
@MainActor
protocol PresenceCheckProvider {
    func launch(
        streamingURL: URL,
        token: String,
        options: WDOPresenceCheckConfiguration.Options,
        presenter: UIViewController,
        onEvent: @escaping @MainActor (PresenceCheckEvent) -> Void
    ) -> PresenceCheckSession
}

/// Server-side operations of the presence check.
protocol PresenceCheckBackend {
    /// ID of the current verification process, if known.
    var presenceCheckProcessId: String? { get }
    /// `true` when the verification is currently in the `presenceCheck` state.
    var isInPresenceCheckState: Bool { get }
    func presenceCheckInit(processId: String) async throws -> [String: Any]
    func presenceCheckSubmit(processId: String) async throws -> WDOVerificationService.Success
}

#endif
