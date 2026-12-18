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

/// Bridges a callback-based operation (optionally backed by a cancellable `Operation`)
/// into Swift concurrency on `@MainActor` with cooperative task cancellation.
///
/// Completion and cancellation compete for the same continuation on `@MainActor`,
/// guaranteeing that the continuation is resumed exactly once.
@MainActor
internal enum CancellableAsyncOperation {

    /// Runs a callback-based operation on `@MainActor` and returns the delivered value.
    ///
    /// - Important: The `done` callback passed to `start` must be invoked on the main thread,
    ///   and must eventually be called unless the enclosing Swift `Task` is cancelled.
    /// - Note: If the task is cancelled before or after `done` delivers a value, the returned
    ///   `Operation` (if any) is cancelled and `CancellationError` is thrown.
    static func run<Value>(
        _ start: (@escaping (Value) -> Void) throws -> Operation?
    ) async throws -> Value {
        MainActor.assertIsolated()
        let box = Box<Value>()
        defer { box.operation = nil }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let value = try await withCheckedThrowingContinuation { continuation in
                box.continuation = continuation
                do {
                    box.operation = try start { value in
                        MainActor.assumeIsolated { box.finish(.success(value)) }
                    }
                } catch {
                    box.finish(.failure(error))
                }
            }
            try Task.checkCancellation()
            return value
        } onCancel: {
            Task { @MainActor in
                box.finish(.failure(CancellationError()))
                box.operation?.cancel()
            }
        }
    }

    /// Runs a `Result`-based callback operation on `@MainActor` and unwraps the delivered `Result`.
    static func runResult<Success, Failure: Error>(
        _ start: (@escaping (Result<Success, Failure>) -> Void) throws -> Operation?
    ) async throws -> Success {
        try await run(start).get()
    }
}

@MainActor
private final class Box<Value> {
    var continuation: CheckedContinuation<Value, Error>?
    var operation: Operation?

    func finish(_ result: Result<Value, Error>) {
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}
