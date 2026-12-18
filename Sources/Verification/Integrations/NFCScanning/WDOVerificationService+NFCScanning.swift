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
import UIKit

public extension WDOVerificationService {

    /// Scans the next document in `.scanDocument` and submits the provider session for verification.
    /// A `FAILED` document is retried up to twice using the same session, without repeating the scan.
    ///
    /// `.finished` indicates submission, not acceptance. Call `status()` after submission or
    /// `.confirmationUploadFailed` to determine whether another scan is needed.
    /// Cancelling the task stops waiting but does not dismiss the scanner or undo a submitted request.
    ///
    /// - Parameters:
    ///   - presenter: View controller from which the scanning UI is presented.
    ///   - configuration: Presentation, capture and styling options.
    ///   - progressCallback: Called on the main actor as the scan progresses.
    /// - Returns: `Success` containing `.processing(.documentUpload)`.
    /// - Throws: `WDONFCScanError` or `CancellationError`.
    @MainActor
    func startNFCScan(
        from presenter: UIViewController,
        configuration: WDONFCScanConfiguration = .init(),
        progressCallback: (@MainActor (WDONFCScanStatus) -> Void)? = nil
    ) async throws -> Success {
        try await nfcScanning.start(
            service: self,
            from: presenter,
            configuration: configuration,
            progressCallback: progressCallback
        )
    }

    /// Callback-based overload of `startNFCScan(from:configuration:progressCallback:)`.
    ///
    /// - Parameters:
    ///   - presenter: View controller from which the scanning UI is presented.
    ///   - configuration: Presentation, capture and styling options.
    ///   - progressCallback: Called on the main actor as the scan progresses.
    ///   - completion: Called on the main actor with `.success(Success)` or `.failure(WDONFCScanError)`.
    /// - Returns: The underlying `Task` so the caller may optionally cancel it.
    @MainActor
    @discardableResult
    func startNFCScan(
        from presenter: UIViewController,
        configuration: WDONFCScanConfiguration = .init(),
        progressCallback: (@MainActor (WDONFCScanStatus) -> Void)? = nil,
        completion: @escaping @MainActor (Result<Success, WDONFCScanError>) -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                let result = try await startNFCScan(
                    from: presenter,
                    configuration: configuration,
                    progressCallback: progressCallback
                )
                completion(.success(result))
            } catch let error as WDONFCScanError {
                completion(.failure(error))
            } catch is CancellationError {
                completion(.failure(WDONFCScanError(reason: .userCancelled)))
            } catch {
                completion(.failure(WDONFCScanError(reason: .vendorError, originalError: error)))
            }
        }
    }
}
#endif
