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

extension WDOVerificationService: PresenceCheckBackend {

    var presenceCheckProcessId: String? { lastStatus?.processId }

    var isInPresenceCheckState: Bool {
        guard let lastStatus, case .presenceCheck? = try? VerificationStatus.from(status: lastStatus) else {
            return false
        }
        return true
    }

    /// Performs the whole presence check: initializes it on the server, runs the liveness check
    /// and confirms the result to the server.
    ///
    /// Call this when the verification is in the `WDOVerificationState.presenceCheck` state.
    /// After this method returns, call `status()` to continue.
    ///
    /// Cancelling the surrounding `Task` cancels the running liveness check and throws `CancellationError`.
    /// If confirmation has already been sent, cancellation does not undo it; call `status()` to resync.
    ///
    /// - Parameters:
    ///   - presenter: View controller that presents the liveness UI.
    ///   - configuration: Configuration of the presence check.
    ///   - progressCallback: Reports the progress of the presence check.
    /// - Returns: Success with the next state to show.
    /// - Throws: `WDOPresenceCheckError`, or `CancellationError` when the task was cancelled.
    @MainActor
    public func startPresenceCheck(
        from presenter: UIViewController,
        configuration: WDOPresenceCheckConfiguration = .init(),
        progressCallback: (@MainActor (WDOPresenceCheckStatus) -> Void)? = nil
    ) async throws -> Success {
        return try await presenceCheckRunner.run(
            backend: self,
            provider: IProovPresenceCheckProvider(),
            presenter: presenter,
            configuration: configuration,
            progressCallback: progressCallback
        )
    }
}

#endif
