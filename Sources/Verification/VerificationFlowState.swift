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

/// Point-in-time capture of the active verification flow used to detect whether
/// an in-flight async operation was superseded by a process change, restart, cancel, or reselection.
internal struct VerificationStateSnapshot {
    let processId: String?
    let state: WDOVerificationState?
    /// Monotonic token from `VerificationFlowState`; changes on any state transition, process change, or reset.
    let generation: UInt64
    /// Monotonic token that changes only when the active process changes or is reset (restart/cancel).
    let processGeneration: UInt64
}

/// Thread-safe container for mutable verification flow state.
/// Encapsulates its `NSLock` so `status`, `state`, and generations can only be accessed atomically.
internal final class VerificationFlowState {

    private struct Storage {
        /// Latest backend status response; determines the active `processId` and `processType`.
        var status: IdentityStatusResponse?
        /// Latest published client verification state (e.g. `.scanDocument`, `.presenceCheck`).
        var state: WDOVerificationState?
        /// Incremented on every process/state transition (except same-document polling refreshes)
        /// so stale async completions can detect invalidation and avoid overwriting newer state.
        var generation: UInt64 = 0
        /// Incremented only on process switch or explicit reset (restart/cancel) so overlapping
        /// `status()` calls within the same process do not cancel each other.
        var processGeneration: UInt64 = 0
    }

    private let lock = NSLock()
    private var storage = Storage()

    /// Executes `body` while holding `lock` to guarantee synchronized access to `storage`.
    /// Must not invoke external callbacks or re-enter `VerificationFlowState` from inside `body`.
    private func use<T>(_ body: (inout Storage) -> T) -> T {
        lock.withLock { body(&storage) }
    }

    /// Atomic snapshot of the current process ID, verification state, and generation tokens.
    var snapshot: VerificationStateSnapshot {
        use {
            VerificationStateSnapshot(
                processId: $0.status?.processId,
                state: $0.state,
                generation: $0.generation,
                processGeneration: $0.processGeneration
            )
        }
    }

    /// Active backend process ID, if known.
    var processId: String? {
        use { $0.status?.processId }
    }

    /// Active backend process type, if known.
    var processType: String? {
        use { $0.status?.processType }
    }

    /// Whether the backend requires explicit user consent before starting verification.
    var consentRequired: Bool? {
        use { $0.status?.consentRequired }
    }

    /// Returns `true` if no invalidating flow transition has occurred since `snapshot` was captured.
    func isCurrent(_ snapshot: VerificationStateSnapshot) -> Bool {
        use { $0.generation == snapshot.generation }
    }

    /// Returns `true` if the active process has not switched or been reset since `snapshot` was captured.
    func isProcessCurrent(_ snapshot: VerificationStateSnapshot) -> Bool {
        use { $0.processGeneration == snapshot.processGeneration }
    }

    /// Updates `status` and returns the resulting snapshot, or `nil` if `snapshot`'s process is already stale.
    /// Switching to a different `processId` clears `state` and bumps both `generation` and `processGeneration`.
    @discardableResult
    func updateStatus(
        _ status: IdentityStatusResponse?,
        ifProcessCurrent snapshot: VerificationStateSnapshot? = nil
    ) -> VerificationStateSnapshot? {
        use {
            if let snapshot, snapshot.processGeneration != $0.processGeneration { return nil }
            let previousProcessId = $0.status?.processId
            if status?.processId != previousProcessId {
                $0.state = nil
                $0.generation &+= 1
                // Only bump processGeneration when switching away from an already-established process,
                // so overlapping initial status() calls on a fresh service instance can both succeed.
                if previousProcessId != nil {
                    $0.processGeneration &+= 1
                }
            }
            $0.status = status
            return VerificationStateSnapshot(
                processId: $0.status?.processId,
                state: $0.state,
                generation: $0.generation,
                processGeneration: $0.processGeneration
            )
        }
    }

    /// Atomically updates `state` if the provided snapshot guard is still current.
    ///
    /// - Parameters:
    ///   - state: New verification state to store.
    ///   - snapshot: When provided, the update is rejected (`false`) if `generation` has moved on.
    ///   - processSnapshot: When provided, the update is rejected (`false`) if `processGeneration` has moved on.
    ///   - forceInvalidation: Forces a generation bump even when `.scanDocument` keeps the same pending document type.
    /// - Returns: `true` if the state was applied, `false` if rejected as stale.
    @discardableResult
    func updateState(
        _ state: WDOVerificationState,
        ifCurrent snapshot: VerificationStateSnapshot? = nil,
        ifProcessCurrent processSnapshot: VerificationStateSnapshot? = nil,
        forceInvalidation: Bool = false
    ) -> Bool {
        use {
            if let snapshot, snapshot.generation != $0.generation { return false }
            if let processSnapshot, processSnapshot.processGeneration != $0.processGeneration { return false }
            // Polling the same pending document must not invalidate a scan already on screen.
            if !forceInvalidation,
               case .scanDocument(let previous) = $0.state,
               case .scanDocument(let current) = state,
               previous.nextDocumentToScan?.type == current.nextDocumentToScan?.type {
                $0.state = state
                return true
            }
            $0.state = state
            $0.generation &+= 1
            return true
        }
    }

    /// Invalidates the flow if `processId` is still the active process.
    @discardableResult
    func reset(for processId: String, clearStatus: Bool) -> Bool {
        use {
            guard $0.status?.processId == processId else { return false }
            if clearStatus { $0.status = nil }
            $0.state = nil
            $0.generation &+= 1
            $0.processGeneration &+= 1
            return true
        }
    }
}
