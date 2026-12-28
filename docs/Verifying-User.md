# Verifying user

If your PowerAuthSDK instance was activated with the `WDOActivationService`, it will be in the state that needs additional verification. Without such verification, it won't be able to properly sign requests.

Additional verification means that the user will need to scan their face and documents like ID and/or passport.

Expected and required document types can be retrieved from the server via configuration endpoints, for example with `WDOConfigurationService.getConfiguration(processType:)`.

## When is the verification needed?

Verification is needed if the `activationFlags` in the `PowerAuthActivationStatus` contains `VERIFICATION_PENDING` or `VERIFICATION_IN_PROGRESS` value.

<!-- begin box info -->
These values can be accessed via the extension methods `verificationPending` and `verificationInProgress`, or simply `needVerification` if one of them is true.
<!-- end -->

Example:

```swift
import WultraDigitalOnboarding
import PowerAuth2

let powerAuth: PowerAuthSDK // configured and activated PowerAuth instance

powerAuth.fetchActivationStatus { status, error in
    if let error = error {
        // handle error
    } else if let status = status {
        // note that `needVerification` property is an extension
        // from the `WultraDigitalOnboarding` space
        if status.needVerification {
            // navigate to the verification flow 
            // and call `WDOVerificationService.status`
        } else {
            // handle PA status
        }
    }
}

```

## Example app flow

<p align="center"><img src="images/verification-mockup.png" alt="Example verification flow" width="100%" /></p>

<!-- begin box info -->
This mockup shows a __happy user flow__ of an example setup. Your usage may vary.   
The final flow (which screens come after another) is controlled by the backend.
<!-- end -->

## Server driven flow

- The screen that should be displayed is driven by the state on the server "session".   
- At the beginning of the verification process, you will call the status which will tell you what to display to the user and which function to call next.
- Each API call returns a result and a next screen to display.
- This repeats until the process is finished or an "endstate state" is presented which terminates the process.

## Possible state values

State is defined by the `WDOVerificationState` enum with the following possibilities:

```swift
/// State which should be presented to the user. Each state represents a separate screen UI that should be presented to the user.
enum WDOVerificationState {
    
    /// Show the verification introduction screen where the user can start the activation.
    ///
    /// If consentRequired is `true`, the next step should be calling `getConsent`. 
    /// Otherwise the next step should be calling the `start`.
    case intro(consentRequired: Bool)
    
    /// Show document selection to the user. Which documents are available and how many
    /// can the user select is up to your backend configuration.
    ///
    /// The next step should be calling the `documentsSetSelectedTypes`.
    case documentsToScanSelect
    
    /// User should scan documents - display UI for the user to scan all necessary documents.
    ///
    /// Call `documentsSubmit` for image uploads, or `startNFCScan` for integrated NFC scanning
    /// (when the `ENABLE_NFC_SCANNING` trait is enabled).
    case scanDocument(_ process: WDOVerificationScanProcess)
    
    /// The system is processing data - show loading with text hint from provided `ProcessingItem`.
    ///
    /// The next step should be calling the `status`.
    case processing(_ item: ProcessingItem)
    
    /// The user should be presented with a presence check.
    /// Presence check is handled by third-party SDK based on the project setup.
    ///
    /// The next step should be calling the `presenceCheckInit` to start the check and `presenceCheckSubmit` to
    /// mark it finished  Note that these methods won't change the status and it's up to the app to handle the process of the presence check.
    case presenceCheck
    
    /// Show enter OTP screen with resend button.
    ///
    /// The next step should be calling the `verifyOTP` with user-entered OTP.
    /// The OTP is usually SMS or email.
    ///
    /// - `remainingAttempts`: Number of remaining attempts to enter the correct OTP. Available after a failed OTP attempt.
    case otp(remainingAttempts: Int?)
    
    /// Show "finish activation" with PIN prompt screen.
    ///
    /// The next step should be calling the `finishActivation` with user entered PIN.
    case activationFinish
    
    /// Verification failed and can be restarted
    ///
    /// The next step should be calling the `restartVerification` or `cancelWholeProcess` based on
    /// the user's decision if he wants to try it again or cancel the process.
    case failed
    
    /// Verification is canceled and the user needs to start again with a new PowerAuth activation.
    ///
    /// The next step should be calling the `PowerAuthSDK.removeActivationLocal()` and starting activation from scratch.
    ///
    /// - `rejectReason`: When the reason is `rejected`, this may contain the rejection reason provided by the server.
    case endstate(_ reason: EndstateReason, rejectReason: String?)
    
    /// Verification was successfully ended. Continue into your app
    case success
}
```

## Creating an instance

To create an instance you will need a `PowerAuthSDK` instance that is __already activated__ or a `WPNNetworkingService` with such a `PowerAuthSDK` instance.

<!-- begin box info -->
[Documentation for `PowerAuthSDK`](https://github.com/wultra/powerauth-mobile-sdk).  
[Documentation for `WPNNetworkingService`](https://github.com/wultra/networking-apple/).
<!-- end -->


Example with `PowerAuthSDK` instance:

```swift
let powerAuth = PowerAuthSDK(configuration: ....)
let verification = WDOVerificationService(
    powerAuth: powerAuth,
    networkingConfig: WPNConfig(baseUrl: "https://server.my/path/")
)
```

Example with `WPNNetworkingService ` instance:

```swift
let powerAuth = PowerAuthSDK(configuration: ....)
let networking = WPNNetworkingService(
    powerAuth: powerAuth, // configured PowerAuthSDK instance
    config: WPNConfig(baseUrl: "https://server.my/path/"),
    serviceName: "MyProjectNetworkingService", // for better debugging
    acceptLanguage: "en" // more info in "Language Configuration" docs section
)
let verification = WDOVerificationService(
    networking: networking
)
```

## Getting the verification status

When entering the verification flow for the first time (for example fresh app start), you need to retrieve the state of the verification.

The same needs to be done after some operation fails and it's not sure what is the next step in the verification process.

Most verification functions return the result and also the state for your convenience of "what next".

Getting the state directly:

```swift
let verification: WDOVerificationService // configured instance
verification.status { result in
    switch result {
    case .success(let statusResult):
        // statusResult.state: WDOVerificationState — navigate to the expected screen
        // statusResult.serverData.processId: String — unique ID of this verification process
        // statusResult.serverData.processType: String — configured type of this verification process
        break
    case .failure(let error):
        if let state = error.state {
            // show expected screen based on the state
        } else {
            // navigate to error screen and show the error in
            // error.cause
        }
    }
}
```

When state is `.processing(.onboardingApproval)`, keep polling `status()` until the backend moves the process forward.

## Starting a re-verification (Re-KYC)

<!-- begin box warning -->
Requires **PA Enrollment Onboarding Server `2.2.3`** or newer. Calling `startReVerification` against an older PA Enrollment Onboarding Server will fail.
<!-- end -->

In some cases, you might require the user to repeat identity verification even though the `PowerAuthSDK` instance is already fully activated and does not need any verification (`needVerification` is `false`).

To start such a process, call `startReVerification`. Unlike `WDOActivationService.start`, this call does not create a new PowerAuth activation - it reuses the current one. You can pass `additionalData` in a similar manner as passing `credentials` to `start`.

Once the re-verification is initialized (after `start(consentApprovedByUser:)` calls `identity/init`), progress is tracked the same way as with a regular verification: `PowerAuthActivationStatus.needVerification` becomes `true` and stays `true` until the process finishes.

```swift
/// Starts a Re-KYC (re-verification) process for an already active PowerAuth instance.
///
/// - Parameters:
///   - processType: The process type identification. If not specified, the default process type will be used.
///   - completion: Callback with the verification status result.
public func startReVerification(processType: String? = nil, completion: @escaping (Result<StatusResult, Fail>) -> Void)

/// Starts a Re-KYC (re-verification) process for an already active PowerAuth instance.
///
/// - Parameters:
///   - additionalData: Custom additional data object passed to the server together with the Re-KYC start request.
///   - processType: The process type identification. If not specified, the default process type will be used.
///   - completion: Callback with the verification status result.
public func startReVerification<T: Encodable>(additionalData: T, processType: String? = nil, completion: @escaping (Result<StatusResult, Fail>) -> Void)
```

`startReVerification` automatically fetches the verification status right after a successful start (same as calling `status()` would).

```swift
let powerAuth: PowerAuthSDK // configured and activated PowerAuth instance
let verification: WDOVerificationService // configured instance, powered by the same PowerAuthSDK instance

// Your app decides on its own when a Re-KYC should be triggered (e.g. a business rule, a server-driven
// prompt, or a dedicated backend call outside of this SDK).
verification.startReVerification { result in
    switch result {
    case .success(let statusResult):
        // display the next state (statusResult.state), same as with a regular verification flow
        break
    case .failure(let error):
        // navigate to the error screen and show the error in
        // error.cause
    }
}

// After an app restart (or any time later), check `needVerification` to find out whether a
// verification (including a Re-KYC started this way) is already in progress and resume it with
// the regular verification flow, e.g. starting from the `documentsToScanSelect` state, without
// calling `startReVerification` again. The backend process can be configured to signal Re-KYC with
// an arbitrary custom flag name instead of the standard one - `reKycInProgress` covers the common
// `RE_KYC_IN_PROGRESS` convention, otherwise check `activationFlags` for your specific flag name.
powerAuth.fetchActivationStatus { status, error in
    guard let status, status.needVerification else {
        return
    }
    // continue with the regular verification flow, e.g. verification.status()
}
```

## Getting the user consent text

When the state is `intro`, and `consentRequired` is true, the first step in the flow is to get the consent text for the user to approve.

If `consentRequired` is false, you can skip this step and call `start(consentApprovedByUser: .notRequired, ...)` directly.

```swift
let verification: WDOVerificationService // configured instance
verification.getConsent { result in 
    switch result {
    case .success(let consentText):
        // show the consent text to the user
        break
    case .failure(let error):
        // navigate to the error screen and show the error in
        // error.cause
    }
}
```

## Approving the user consent

When `status()` returns `.intro(consentRequired: true)`, display the consent text to the user and let the user approve or reject it.

If the user __declines the consent__, call `start(consentApprovedByUser: .declined, ...)` which will return the user to the intro screen.

If the user chooses to __accept the consent__, call `start(consentApprovedByUser: .approved, ...)` function. If successful, `documentsToScanSelect` state will be returned.

```swift
let verification: WDOVerificationService // configured instance
verification.start(consentApprovedByUser: .approved) { result in 
    switch result {
    case .success(let state):
        // state will be in the `documentsToScanSelect` case here - display the document selector
        break
    case .failure(let error):
        if let state = error.state {
            // show expected screen based on the state
        } else {
            // navigate to the error screen and show the error in
            // error.cause
        }
    }
}
```

## Set document types to scan

After the user approves the consent, present a document selector for documents which will be scanned. The number and types of documents (or other rules like 1 type required) are completely dependent on your backend system integration, frontend SDK does not provide any hint for this configuration.

For example, your system might require a national ID and one additional document like a driver's license, passport, or any other government-issued personal document.

```swift
let verification: WDOVerificationService // configured instance
let documentsToScan: [WDODocumentType] = ["ID_CARD", "DRIVING_LICENSE"]
verification.documentsSetSelectedTypes(types: documentsToScan) { result in 
    switch result {
    case .success(let state):
        // state will be in the `scanDocument` case here - display the document scanner
        break
    case .failure(let error):
        if let state = error.state {
            // show expected screen based on the state
        } else {
            // navigate to the error screen and show the error in
            // error.cause
        }
    }
}
```

## Configuring the "Document Scan SDK"

<!-- begin box info -->
This step does not move the state of the process but is a "stand-alone" API call.
<!-- end -->

Some third-party scanners require server-side initialization. The integrated NFC scanner handles this automatically.

If your chosen scanning SDK requires such a step, use this function to retrieve necessary data from the server.

ZenID RecogLib_iOS integration example:

```swift
let verification: WDOVerificationService // configured instance

let documentsToScan = ["ID_CARD", "DRIVING_LICENSE"]
    
verification.documentsSetSelectedTypes(types: documentsToScan) { result in
    switch result {
    case .success(let result):
        // state will be in the `scanDocument` case here - tell the user to start scanning required documents
        // in the `scanDocument` case, process object `WDOVerificationScanProcess` is present which will
        // tell you the status of each document and also provide you `nextDocumentToScan` - the document that should be scanned next
        break
    case .failure(let error):
        // handle error
        break
    }
}
```

## Scanning a document

When the state of the process is `scanDocument` with the `WDOVerificationScanProcess` parameter, you need to present a document scan UI to the user. This UI needs
to guide through the scanning process - scanning one document after another and both sides (if the document requires so).

### Integrated NFC Document Scanning

When your Enrollment Onboarding Server is configured with the ReadID document verification provider (`ID_CARD` and `PASSPORT`, `sideCount: 1`) and you enable the `ENABLE_NFC_SCANNING` SwiftPM trait (see [SDK Integration](SDK-Integration.md#integrated-nfc-document-scanning-enable_nfc_scanning)), call `startNFCScan(...)` directly when `status()` returns `.scanDocument`:

```swift
var config = WDONFCScanConfiguration()
config.presentationStyle = .modal(.fullScreen)
config.options.language = "en"

do {
    let result = try await verification.startNFCScan(
        from: self,
        configuration: config
    ) { status in
        switch status {
        case .initiating:
            // Show loading indicator
            break
        case .scanning:
            // Scanning the document via the scanner UI
            break
        case .uploading:
            // Uploading verification to backend
            break
        case .finished:
            // Scanning and confirmation submission finished; call verification.status() next
            break
        case .userCancel:
            // User cancelled NFC scanning
            break
        case .error(let error):
            // Handle WDONFCScanError
            _ = error
        }
    }
    // result.state is .processing(.documentUpload); poll verification.status() next
    _ = result
} catch is CancellationError {
    // The task stopped waiting. The scanner may still be on screen.
} catch let error as WDONFCScanError {
    switch error.reason {
    case .userCancelled:
        // Let the user retry or go back
        break
    case .nfcNotSupported:
        // Device does not support NFC
        break
    case .confirmationUploadFailed:
        // Call verification.status() to check whether the backend accepted the document
        break
    default:
        // Display error
        break
    }
}
```

`startNFCScan(...)` handles backend SDK credential retrieval (`/api/identity/document/init-sdk`), presenting the NFC scanning UI, submitting the provider session (`/api/identity/document/verify`), and retrying transient `FAILED` verification responses up to two additional times with the same session ID. A callback-based overload returning a cancellable `Task<Void, Never>` with `completion: (Result<Success, WDONFCScanError>) -> Void` is also available. Reaching `.finished` and returning `.processing(.documentUpload)` means scanning and confirmation submission completed — not that the document was accepted. Always call `status()` next to determine acceptance, rejection, re-scan requirements, or advancement to `.presenceCheck`.

Cancelling the Swift task does not dismiss the scanner. Until the user leaves that UI, another scan on the same service throws `.alreadyInProgress`. If cancellation occurs during submission, call `status()` before retrying: the server may already have received the request.

### Custom / Image-based Document Scanning

The whole UI and document scanning process is up to you and the 3rd party library you choose to use.

<!-- begin box warning -->
This step is the most complicated in the process as you need to integrate this SDK, another document-scanning SDK, and integrate your server-side expected logic. To
make sure everything goes as smoothly as possible, ask your project management to provide you with a detailed description/document of the required scenarios and expected documents
for your implementation.
<!-- end -->

## Uploading a document

When a document is scanned (both sides when required), it needs to be uploaded to the server.

<!-- begin box warning -->
__Images of the document should not be bigger than 1MB. Files that are too big will take longer time to upload and process on the server.__
<!-- end -->

To upload a document, use `documentsSubmit` function. Each side of a document is a single `WDODocumentFile` instance.

Example:

```swift
let verification: WDOVerificationService // configured instance

let passportToUpload = WDODocumentFile(
    data: Data(...), // raw image data from the document scanning library/photo camera
    type: "PASSPORT",
    side: WDODocumentSide.front, // passport has only front side
    originalDocumentId: nil, // use only when re-uploading the file (for example when first upload was rejected because of a blur)
    dataSignature: nil // optional, use when provided by the document scanning library
)

verification.documentsSubmit(
    files: [passportToUpload],
    progressCallback: { percentUploadProgress in
        // report upload progress
    }
) { result in
    switch result {
    case .success(let result):
        // state here will be "processing" - telling you that the file is being processed on the server
        break
    case .failure(let error):
        // handle error
        break
    }
}

```

### `WDODocumentFile`

```swift
class WDODocumentFile {
    /// Raw data to upload. Make sure that the data aren't too big, hundreds of kbs should be enough.
    public var data: Data
    /// Image signature. Use only when the scan SDK supports this.
    public var dataSignature: String?
    /// Type of the document (for example "ID_CARD").
    public let type: WDODocumentType
    /// Side of the document (`front` if the document is one-sided or only one side is expected).
    public let side: WDODocumentSide
    /// For image reuploading when the previous file of the same document was rejected.
    /// Without specifying this value, the document side won't be overwritten.
    public let originalDocumentId: String?
    
    /// Image of a document that can be sent to the backend for Identity Verification.
    ///
    /// - Parameters:
    ///   - scannedDocument: Document to upload.
    ///   - data: Raw image data.  Make sure that the data aren't too big, hundreds of kbs should be enough.
    ///   - side: The side of the document that the image captures.
    ///   - dataSignature: Signature of the image data. Optional, use only when the scan SDK supports this. `nil` by default.
    public convenience init(scannedDocument: WDOScannedDocument, data: Data, side: WDODocumentSide, dataSignature: String? = nil)
    
    /// Image of a document that can be sent to the backend for Identity Verification.
    ///
    /// - Parameters:
    ///   - data: Raw image data.  Make sure that the data aren't too big, hundreds of kbs should be enough.
    ///   - type: The type of the document.
    ///   - side: The side of the document the the image captures
    ///   - originalDocumentId: Original document ID In case of a reupload. If you've previously uploaded this type and side and won't specify the previous ID, the image won't be overwritten.
    ///   - dataSignature: Signature of the image data. Optional, use only when the scan SDK supports this. `nil` by default.
    public convenience init(data: Data, type: WDODocumentType, side: WDODocumentSide, originalDocumentId: String?, dataSignature: String? = nil)
}
```

<!-- begin box info -->
To create an instance of the `WDODocumentFile`, you can use `WDOScannedDocument.createFileForUpload`. The `WDOScannedDocument` is returned in the process status as a "next document to scan".
<!-- end -->

## Presence check

### Presence check with iProov

When `status()` reports `.presenceCheck`, use `startPresenceCheck` to initialize the check on the server, run iProov, and send confirmation to the server. This method is available when the `ENABLE_LIVENESS_VERIFICATION` package trait is enabled (see [SDK Integration](SDK-Integration.md#liveness-verification-iproov)):

```swift
@MainActor
public func startPresenceCheck(
    from presenter: UIViewController,
    configuration: WDOPresenceCheckConfiguration = .init(),
    progressCallback: (@MainActor (WDOPresenceCheckStatus) -> Void)? = nil
) async throws -> WDOVerificationService.Success
```

- `presenter` is the view controller on top of which the liveness UI is presented.
- `configuration` mirrors the iProov options (streaming URL, filter, colors, strings, accessibility, ...). The defaults work out of the box. If the server provides a streaming URL in the presence check attributes, it takes precedence over `configuration.url`.
- `progressCallback` reports `WDOPresenceCheckStatus`: `retrievingToken`, `starting`, `ready`, `processing(progress:message:)`, `uploadingConfirmation`, `finished`, `userCancel` and `error(WDOPresenceCheckError)`.

The method throws `WDOPresenceCheckError` with one of the following `reason` values: `invalidState`, `alreadyInProgress`, `tokenRetrievalFailed`, `missingVerificationToken`, `invalidStreamingURL`, `userCancelled`, `confirmationUploadFailed` or `vendorError`. The `originalError` property carries the underlying error, if any. When the surrounding `Task` is cancelled, the running check is cancelled and `CancellationError` is thrown.

Cancelling the task does not undo a confirmation that has already been sent. Call `status()` to resync with the server.

When the liveness service reports a failed scan, the confirmation is still sent to the server, which makes the final decision. After the method returns, call `status` to obtain the next state.

```swift
do {
    let result = try await verificationService.startPresenceCheck(from: viewController) { status in
        print("Presence check status: \(status)")
    }
    // result.state is `.processing(.verifyingPresence)`, continue with `status`
} catch let error as WDOPresenceCheckError {
    // handle the error based on error.reason
} catch is CancellationError {
    // the task was cancelled
}
```

<!-- begin box info -->
Your app needs the `NSCameraUsageDescription` key in its `Info.plist`.
<!-- end -->

For legacy direct integrations with the trait disabled, use `presenceCheckInit` before launching your provider and `presenceCheckSubmit` after the provider finishes.

## Verify OTP

After the presence check is finished, the user will receive an SMS/email OTP and the `otp` state will be reported. When this state is received, prompt the user for the OTP and verify it via `verifyOTP` method.

The `otp` state contains the number of remaining OTP attempts. The resend cooldown is available from `WDOConfigurationResponse.otpResendPeriodSeconds`, returned by `WDOConfigurationService.getConfiguration(processType:)`. When attempts are depleted, the error state is returned.

Example:

```swift
let verification: WDOVerificationService // configured instance

let userOTP = "123456"

verification.verifyOTP(otp: userOTP) { result in
    switch result {
    case .success(let result):
        // React to a new state returned in the result
        break
    case .failure(let error):
        // handle error
        break
    }
}
```

## Finalizing the verification (optional)

When the state `activationFinish` is received, prompt the user for a PIN code.

This PIN code is then used to activate a new `PowerAuthSDK` object that will be used for signing requests.

Once the new `PowerAuthSDK` instance is activated, the verification process is finished, and the user can proceed to the main app flow *with the new `PowerAuthSDK` instance*.

<!-- begin box info -->
If the user's PIN used for the original activation should be equal to the one used for the new activation, then set the `validatePassword` parameter to `true` in the `finishActivation` call.
<!-- end -->

Example:

```swift
let verification: WDOVerificationService // configured instance
let newPaInstance: PowerAuthSDK // new PowerAuth instance to be activated and then used in the app
let password = PowerAuthPassword(string: "1234") // user entered PIN code
verification.finishActivation(
    newPowerAuthInstance: newPaInstance, 
    newActivationName: "my-new-activation-name", 
    newPassword: password, 
    validatePassword: true, 
    userIdentification: nil
) { result in
    switch result {
    case .success(let data):
        // When here, the newPaInstance is activated and ready to use (to sign requests and so on).
        // The original PowerAuthSDK instance used for the verification will be in the `REMOVED` state and the `verification` instance can't be used anymore.
    case .failure(let error):
        // handle error
    }
}
```

## Success state

When a whole verification is finished, you will receive the `success` state. Show a success screen and navigate the user to a common activated flow.

At the same time, the verification flags from the PowerAuth status are removed.

## Failed state

When the process fails, a `failed` state is returned. This means that the current verification process has failed and the user can restart it (by calling the `restartVerification` function) and start again (by showing the intro).

## Endstate state

When the activation is no longer able to be verified (for example did several failed attempts or took too long to finish), the `endstate` state is returned. In this state there's nothing the user can do to continue. `cancelWholeProcess` shall be called and `removeActivationLocal` should be called on the PowerAuthSDK object. After that, the user should be put into the "fresh install" state.

When the reason is `rejected`, the `rejectReason` field may contain additional details about why the verification was rejected (if provided by the server).

## Read next

- [Error Handling](Error-Handling.md)
