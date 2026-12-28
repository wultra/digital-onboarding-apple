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

/// Progress status reported during an integrated NFC document scanning flow.
public enum WDONFCScanStatus {

    /// Initiating the NFC scanning session with the backend.
    case initiating

    /// Scanning the document via the vendor NFC scanner UI.
    case scanning

    /// Uploading the completed NFC scan session to the backend for verification.
    case uploading

    /// The NFC scanning flow and confirmation submission completed.
    ///
    /// Note that this indicates the scanning and backend submission step finished, not that the document
    /// was accepted. Call `WDOVerificationService.status()` to determine acceptance, rejection, or the next step.
    case finished

    /// The user cancelled the NFC scanning flow.
    case userCancel

    /// The NFC scanning flow failed with an error.
    case error(WDONFCScanError)
}
#endif
