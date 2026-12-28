//
// Copyright 2023 Wultra s.r.o.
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
import PowerAuth2
import WultraPowerAuthNetworking

/// Service that can verify a previously activated PowerAuthSDK instance.
///
/// When a PowerAuthSDK instance was activated with weak credentials via `WDOActivationService`, the user needs to verify his genuine presence.
/// This can be confirmed in the `PowerAuthActivationStatus.needVerification`, which will be `true`.
///
/// This service operates against Wultra Onboarding server (usually ending with `/enrollment-onboarding-server`), and you need to configure a networking service with the right URL.
public class WDOVerificationService: WDOBaseService {
    
    // MARK: Public Properties
    
    /// Delegate that retrieves information about the verification and activation changes.
    public weak var delegate: WDOVerificationServiceDelegate?
    
    /// Type of the process.
    ///
    /// The value is available after a successful status call.
    public var processType: String? { flow.processType }

    // MARK: - Internal properties

    internal let flow = VerificationFlowState()

    #if ENABLE_NFC_SCANNING
    /// Coordinates integrated NFC scanning (re-entrancy lock, vendor adapter, backend transport).
    @MainActor internal lazy var nfcScanning = NFCScanningController(adapter: ReadIDNFCScanningAdapter(), backend: DefaultNFCScanBackend(service: self))
    #endif
    
    #if ENABLE_LIVENESS_VERIFICATION
    let presenceCheckRunner = PresenceCheckRunner()
    #endif
    
    // MARK: - Public API
    
    /// Status of the verification.
    ///
    /// - Parameter completion: Callback with the result.
    public func status(completion: @escaping (Result<StatusResult, Fail>) -> Void) {

        D.debug("Retrieving verification status.")
        let initialSnapshot = flow.snapshot

        api.identityVerification.getStatus { [weak self] result in

            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }

            switch result {
            case .success(let response):

                D.info("Verification status successfully retrieved.")
                guard let statusSnapshot = self.flow.updateStatus(response, ifProcessCurrent: initialSnapshot) else {
                    completion(.failure(.init(.init(reason: .canceled))))
                    return
                }

                switch response.status {
                case .failed, .rejected, .notInitialized, .accepted:
                    D.debug("Status \(response.status) - clearing cache.")
                    WDOVerificationScanProcess.clearCache(for: response.processId)
                default:
                    break
                }

                let makeResult = { (state: WDOVerificationState) -> StatusResult in
                    StatusResult(state: state, serverData: ProcessServerData(processId: response.processId, processType: response.processType))
                }

                let vf: VerificationStatus
                do {
                    vf = try VerificationStatus.from(status: response)
                } catch {
                    D.error(error)
                    if let wpnError = error as? WPNError {
                        self.markCompleted(wpnError, ifProcessCurrent: statusSnapshot, completion)
                    } else {
                        self.markCompleted(.failure(Fail(.init(reason: .unknown))), ifProcessCurrent: statusSnapshot, completion)
                    }
                    return
                }

                D.info("Verification status: \(vf)")
                switch vf {
                case .intro(let consentRequired):
                    self.markCompleted(.success(makeResult(.intro(consentRequired: consentRequired))), ifProcessCurrent: statusSnapshot, completion)
                case .documentScan:
                    D.debug("Verifying documents status")
                    self.api.identityVerification.documentsStatus(processId: response.processId) { [weak self] docsResult in
                        guard let self else {
                            completion(.failure(.init(.init(reason: .unknown))))
                            return
                        }
                        guard self.flow.isCurrent(statusSnapshot) else {
                            completion(.failure(.init(.init(reason: .canceled))))
                            return
                        }
                        switch docsResult {
                        case .success(let docsResponse):

                            D.info("Documents status retrieved.")

                            if let cachedProcess = WDOVerificationScanProcess.loadFromCache(for: response.processId) {

                                let documents = cachedProcess.feed(docsResponse.documents)
                                cachedProcess.saveToCache(for: response.processId) // Persist updated server IDs to cache
                                if documents.contains(where: { $0.action == .error }) {
                                    D.debug("At least one document in error state")
                                    self.markCompleted(.success(makeResult(.scanDocument(cachedProcess))), ifCurrent: statusSnapshot, completion)
                                } else if !documents.isEmpty && documents.allSatisfy({ $0.action == .proceed }) {
                                    if cachedProcess.nextDocumentToScan != nil {
                                        // All documents on the backend are accepted, but the user has selected more documents to scan
                                        D.debug("All documents accepted, but we are expecting more documents to scan")
                                        self.markCompleted(.success(makeResult(.scanDocument(cachedProcess))), ifCurrent: statusSnapshot, completion)
                                    } else {
                                        // Corner case: verification status returns documentUpload, but all documents are already accepted
                                        // (the change happens between the two API calls)
                                        D.debug("All documents accepted, proceeding")
                                        self.markCompleted(.success(makeResult(.processing(.documentVerification))), ifCurrent: statusSnapshot, completion)
                                    }
                                } else if documents.contains(where: { $0.action == .wait }) {
                                    D.debug("At least one document still in progress, moving to processing")
                                    self.markCompleted(.success(makeResult(.processing(.documentVerification))), ifCurrent: statusSnapshot, completion)
                                } else if documents.isEmpty {
                                    self.markCompleted(.success(makeResult(.scanDocument(cachedProcess))), ifCurrent: statusSnapshot, completion)
                                } else {
                                    // TODO: is this ok?
                                    self.markCompleted(.success(makeResult(.failed)), ifCurrent: statusSnapshot, completion)
                                }
                            } else {
                                if docsResponse.documents.isEmpty {
                                    self.markCompleted(.success(makeResult(.documentsToScanSelect)), ifCurrent: statusSnapshot, completion)
                                } else {
                                    self.markCompleted(.success(makeResult(.failed)), ifCurrent: statusSnapshot, completion)
                                }
                            }

                        case .failure(let error):
                            D.error(error)
                            self.markCompleted(error, ifCurrent: statusSnapshot, completion)
                        }
                    }
                case .presenceCheck:
                    self.markCompleted(.success(makeResult(.presenceCheck)), ifProcessCurrent: statusSnapshot, completion)
                case .statusCheck(let reason):
                    self.markCompleted(.success(makeResult(.processing(.from(reason)))), ifProcessCurrent: statusSnapshot, completion)
                case .otp:
                    self.markCompleted(.success(makeResult(.otp(remainingAttempts: nil))), ifProcessCurrent: statusSnapshot, completion)
                case .activationFinish:
                    self.markCompleted(.success(makeResult(.activationFinish)), ifProcessCurrent: statusSnapshot, completion)
                case .failed:
                    self.markCompleted(.success(makeResult(.failed)), ifProcessCurrent: statusSnapshot, completion)
                case .rejected:
                    self.markCompleted(.success(makeResult(.endstate(.rejected, rejectReason: response.rejectReason))), ifProcessCurrent: statusSnapshot, completion)
                case .success:
                    self.markCompleted(.success(makeResult(.success)), ifProcessCurrent: statusSnapshot, completion)
                }
            case .failure(let error):
                D.error(error)
                self.markCompleted(error, ifProcessCurrent: initialSnapshot, completion)
            }
        }
    }
    
    /// Starts a Re-KYC (re-verification) process for an already active PowerAuth instance.
    ///
    /// This automatically fetches the verification status after a successful start, same as `status()`
    /// would.
    ///
    /// - Parameters:
    ///   - additionalData: Custom additional data object passed to the server together with the Re-KYC start request.
    ///   - processType: The process type identification. If not specified, the default process type will be used.
    ///   - completion: Callback with the verification status result.
    public func startReVerification<T: Encodable>(
        additionalData: T,
        processType: String? = nil,
        completion: @escaping (Result<StatusResult, Fail>) -> Void
    ) {
        D.debug("Starting re-verification, processType: \(processType ?? "default")")
        api.identityVerification.startReVerification(additionalData: additionalData, processType: processType) { [weak self] result in
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            result.onSuccess {
                D.info("Re-verification started successfully.")
                D.debug(" - processId: \($0.processId)")
                self.status(completion: completion)
            }.onError {
                self.markCompleted($0, completion)
            }
        }
    }
    
    /// Starts a Re-KYC (re-verification) process for an already active PowerAuth instance.
    ///
    /// This automatically fetches the verification status after a successful start, same as `status()`
    /// would.
    ///
    /// - Parameters:
    ///   - processType: The process type identification. If not specified, the default process type will be used.
    ///   - completion: Callback with the verification status result.
    public func startReVerification(
        processType: String? = nil,
        completion: @escaping (Result<StatusResult, Fail>) -> Void
    ) {
        startReVerification(additionalData: DefaultReVerificationData(), processType: processType, completion: completion)
    }
    
    /// Returns consent text for the user to approve. The content of the text depends on the server configuration and might be plain text or HTML.
    ///
    /// Consent text explains how the service will handle his document photos or selfie scans.
    ///
    /// - Parameter completion: Callback with the consent text.
    public func getConsent(completion: @escaping (Result<String, Fail>) -> Void) {
        D.debug("Getting consent.")
        guard let processId = guardProcessId(completion) else {
            return
        }
        api.identityVerification.getConsentText(processId: processId) { result in
            result.onSuccess {
                D.info("Consent data retrieved.")
                completion(.success($0))
            }.onError {
                D.error($0)
                completion(.failure(.init($0)))
            }
        }
    }
    
    /// Start the identity verification after the user approved the consent (if required)
    ///
    /// - Parameters:
    ///   - consentApprovedByUser: Response of the user to the consent.
    ///   - completion: Callback with the result.
    public func start(
        consentApprovedByUser: ConsentResponse,
        completion: @escaping (Result<Success, Fail>) -> Void
    ) {
        D.debug("Starting verification with consent response: \(consentApprovedByUser.rawValue)")
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        switch consentApprovedByUser {
        case .approved:
            D.info("User approved consent - resolving on server")
            api.identityVerification.resolveConsent(processId: processId, approved: true) { [weak self] result in
                guard let self else {
                    completion(.failure(.init(.init(reason: .unknown))))
                    return
                }
                result.onSuccess {
                    D.info("Consent granted - starting verification process.")
                    self.startProcess(processId: processId, completion: completion)
                }.onError { err in
                    D.error(err)
                    self.markCompleted(err, completion)
                }
            }
        case .declined:
            D.info("User declined consent - returning to intro state")
            api.identityVerification.resolveConsent(processId: processId, approved: false) { [weak self] result in
                guard let self else {
                    completion(.failure(.init(.init(reason: .unknown))))
                    return
                }
                result.onSuccess {
                    let consentRequired = self.flow.consentRequired ?? true
                    self.markCompleted(.success(.intro(consentRequired: consentRequired)), completion)
                }.onError {
                    D.error($0)
                    self.markCompleted($0, completion)
                }
            }
        case .notRequired:
            D.info("Consent not required - start verification process immediately")
            startProcess(processId: processId, completion: completion)
        }
    }
    
    /// Get the token for the document scanning SDK, when required.
    ///
    /// This is needed, for example, for ZenID provider.
    ///
    /// - Parameters:
    ///   - challenge: SDK generated challenge for the server.
    ///   - completion: Callback with the token for the SDK.
    public func documentsInitSDK(challenge: String, completion: @escaping (Result<String, Fail>) -> Void) {
        
        D.debug("Initiating document scan SDK.")
        
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        api.identityVerification.initScanSDK(processId: processId, challenge: challenge) { [weak self] result in
            guard let self = self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            result.onSuccess {
                D.info("Document init successful.")
                self.markCompleted(.success($0), completion)
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    
    /// Set which documents will be scanned.
    ///
    /// Note that this needs to be in sync with what the server expects based on the configuration.
    ///
    /// - Parameters:
    ///   - types: Types of documents to scan.
    ///   - completion: Callback with the result.
    public func documentsSetSelectedTypes(types: [WDODocumentType], completion: @escaping (Result<Success, Fail>) -> Void) {
        // TODO: We should maybe verify that we're in the expected state here?
        D.debug("Selecting document types - \(types).")
        let process = WDOVerificationScanProcess(types: types)
        if let processId = flow.processId {
            process.saveToCache(for: processId)
        }
        // Force generation bump so any active scan for a previous selection is invalidated.
        markCompleted(.success(.scanDocument(process)), forceInvalidation: true, completion)
    }
    
    /// Upload document files to the server. The order of the documents is up to you. Make sure that uploaded documents are a reasonable size so you're not uploading large files.
    ///
    /// If you're uploading the same document file again, you need to include the `originalDocumentId` otherwise it will be rejected by the server.
    ///
    /// - Parameters:
    ///   - files: Document files to upload.
    ///   - progressCallback: Upload progress callback.
    ///   - completion: Callback with the result.
    public func documentsSubmit(files: [WDODocumentFile], progressCallback: @escaping (Double) -> Void, completion: @escaping (Result<Success, Fail>) -> Void) {
        
        D.debug("Submitting files.")
        
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        // Temp: auto-assign originalDocumentId from cached process data when not provided.
        // This is a workaround until the backend resolves the originalDocumentId automatically.
        let resolvedFiles: [WDODocumentFile]
        if let cached = WDOVerificationScanProcess.loadFromCache(for: processId) {
            resolvedFiles = files.map { file in
                // only process files without originalDocumentId
                guard file.originalDocumentId == nil else { return file }
                let serverId = cached.documents
                    .first { $0.type == file.type }?
                    .sides.first { $0.type == file.side }?
                    .serverId
                // if the server ID is not found, just return the file
                guard let serverId else { return file }
                D.debug("Document \(file.type) is missing originalDocumentId, using \(serverId) that was found in the cached process.")
                // now create "copy" of the file
                return WDODocumentFile(data: file.data, dataSignature: file.dataSignature, type: file.type, side: file.side, originalDocumentId: serverId)
            }
        } else {
            resolvedFiles = files
        }
        
        _testing_Callback?("SBMT", resolvedFiles) // send to test to process

        DispatchQueue.global(qos: .userInitiated).async {
            let data = DocumentPayloadBuilder.build(processId: processId, files: resolvedFiles)
            self.api.identityVerification.submitDocuments(data: data, progressCallback: progressCallback) { [weak self] result in
                guard let self else {
                    completion(.failure(.init(.init(reason: .unknown))))
                    return
                }
                result.onSuccess {
                    D.info("Documents submitted")
                    self.markCompleted(.success(.processing(.documentUpload)), completion)
                }.onError {
                    D.error($0)
                    self.markCompleted($0, completion)
                }
            }
        }
    }
    
    #if !ENABLE_LIVENESS_VERIFICATION
    /// Initiates the presence check. This returns attributes that are needed to start the 3rd party SDK (if needed).
    ///
    /// - Parameter completion: Callback with the result.
    public func presenceCheckInit(completion: @escaping (Result<[String: Any], Fail>) -> Void) {
        guard let processId = guardProcessId(completion) else {
            return
        }
        presenceCheckInit(processId: processId, completion: completion)
    }
    #endif
    
    /// Variant bound to an explicit process, so the request cannot be affected by a concurrent status update.
    func presenceCheckInit(processId: String, completion: @escaping (Result<[String: Any], Fail>) -> Void) {
        
        D.debug("Initiating presence check.")
        
        api.identityVerification.presenceCheckInit(processId: processId) { [weak self] result in
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            result.onSuccess {
                D.info("Presence check initiated.")
                self.markCompleted(.success($0.attributes), completion)
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    
    #if !ENABLE_LIVENESS_VERIFICATION
    /// Call when presence check was finished in the 3rd party SDK.
    ///
    /// - Parameter completion: Callback with the result.
    public func presenceCheckSubmit(completion: @escaping (Result<Success, Fail>) -> Void) {
        guard let processId = guardProcessId(completion) else {
            return
        }
        presenceCheckSubmit(processId: processId, completion: completion)
    }
    #endif
    
    /// Variant bound to an explicit process, so the request cannot be affected by a concurrent status update.
    func presenceCheckSubmit(processId: String, completion: @escaping (Result<Success, Fail>) -> Void) {
        
        D.debug("Marking presence check finished.")
        
        api.identityVerification.presenceCheckSubmit(processId: processId) { [weak self] result in
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            result.onSuccess {
                D.info("Presence check submitted")
                self.markCompleted(.success(.processing(.verifyingPresence)), completion)
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    
    /// Verification restart. When successfully called, intro screen should be presented.
    ///
    /// - Parameter completion: Callback with the result.
    public func restartVerification(completion: @escaping (Result<Success, Fail>) -> Void) {
        
        D.debug("Restarting verification process.")
        
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        api.identityVerification.cleanup(processId: processId) { [weak self] result in
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            result.onSuccess {
                D.info("Verification process restarted.")
                guard self.resetFlow(for: processId, clearStatus: false) else {
                    completion(.failure(.init(.init(reason: .canceled))))
                    return
                }
                self.status { statusResult in
                    completion(statusResult.map { Success($0.state) })
                }
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    
    /// Cancel the whole activation/verification. After this, it is no longer possible to call any API of this library. The PowerAuth activation should be removed and a new activation started.
    ///
    /// - Parameter completion: Callback with the result.
    public func cancelWholeProcess(completion: @escaping (Result<Void, Fail>) -> Void) {
        
        D.debug("Canceling whole verification process.")
        
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        api.onboarding.cancel(processId: processId) { [weak self] result in
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            result.onSuccess {
                D.info("Verification process was canceled.")
                self.resetFlow(for: processId, clearStatus: true)
                self.markCompleted(.success(()), completion)
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    
    /// Finishes verification by creating a new PowerAuth activation on a given `newPowerAuthInstance`.
    ///
    /// Needs to be called when `activationFinish` next step is returned from the `status()` call.
    ///
    /// The method verifies that the provided `password` is the same as used in the original activation
    /// (if `validatePassword` is set to `true`), then it calls the server API to finish
    /// the verification and obtain the activation code for the new activation. Finally, it creates
    /// a new activation on the `newPowerAuthInstance` using the obtained activation code and persists it
    /// with the provided `newPassword`.
    ///
    /// After successful completion, the original PowerAuth instance becomes invalid (`removed` state) and cannot be used anymore.
    ///
    /// - Parameters:
    ///   - newPowerAuthInstance PowerAuth instance where to create new activation. This instance must not have an existing activation.
    ///   - newActivationName Name of the new activation to be created on `newPowerAuthInstance`.
    ///   - newPassword Password to protect the new activation. In case `validatePassword` is `true`, this password must match the password of the original activation.
    ///   - validatePassword If set to `true`, the method verifies that the provided `newPassword` matches the password of the original activation.
    ///   - userIdentification Optional user identification object to be sent to the server during the finish activation process.
    ///   - completion Completion with the result.
    public func finishActivation(
        newPowerAuthInstance: PowerAuthSDK,
        newActivationName: String,
        newPassword: PowerAuthPassword,
        validatePassword: Bool,
        userIdentification: Encodable?,
        completion: @escaping (Result<Success, Fail>) -> Void
    ) {

        D.debug("Finishing activation.")
        
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        guard newPowerAuthInstance.canStartActivation() else {
            D.error("finishActivation - cannot activate, the `newPowerAuthInstance` is not in a state that allows it")
            completion(.failure(.init(.init(reason: .wdo_cannot_activate))))
            return
        }

        // Validate the password first (if required)
        validatePasswordIfRequired(required: validatePassword, password: newPassword) { [weak self] validateError in
            
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            
            // Password validation failed -> report and return
            if let validateError {
                D.error("finishActivation - password validation failed : \(validateError)")
                self.markCompleted(WPNError(reason: .wdo_password_invalid, error: validateError), completion)
                return
            }
            
            // Proceed with finish activation API call to retrieve the activation code
            self.api.identityVerification.finishActivation(processId: processId, userIdentification: userIdentification) { [weak self] result in
                
                guard let self else {
                    completion(.failure(.init(.init(reason: .unknown))))
                    return
                }
                
                // make sure we received the activation code
                guard let response = result.success else {
                    
                    let error = result.error ?? WPNError(reason: .unknown)
                    
                    // Finish activation API call failed
                    D.error("finishActivation failed : \(error)")
                    self.markCompleted(error, completion)
                    return
                }
                    
                D.info("finishActivation call was successful.")
                
                // Prepare PowerAuth activation with retrieved activation code
                let activation: PowerAuthActivation
                do {
                    activation = try PowerAuthActivation(
                        activationCode: response.activationCode,
                        name: newActivationName
                    )
                } catch let e {
                    // failed to create PowerAuthActivation object
                    self.markCompleted(.failure(.init(.wrap(.wdo_activation_failed, e))), completion)
                    return
                }
                
                // Create new activation on the new (fresh) instance
                newPowerAuthInstance.createActivation(activation) { [weak self] _, error in
                    
                    guard let self else {
                        completion(.failure(.init(.init(reason: .unknown))))
                        return
                    }
                    
                    // handleError helper function
                    func handleError(_ error: Error, reason: String) {
                        // clean the new instance in case the activation is in progress
                        if newPowerAuthInstance.canStartActivation() == false {
                            newPowerAuthInstance.removeActivationLocal()
                        }
                        // report the error
                        D.error("finishActivation failed - \(reason): \(error.localizedDescription)")
                        self.markCompleted(.failure(.init(.wrap(.wdo_activation_failed, error))), completion)
                    }
                    
                    // in case of error (probably server/networking), report error
                    guard error == nil else {
                        handleError(error!, reason: "failed to create activation")
                        return
                    }
                    
                    // persist the activation with the provided password
                    newPowerAuthInstance.persistActivation(withPassword: newPassword) { [weak self] persistError in
                        guard let self else {
                            completion(.failure(.init(.init(reason: .unknown))))
                            return
                        }
                        if let persistError {
                            handleError(persistError, reason: "failed to persist activation")
                        } else {
                            self.markCompleted(.success(.success), completion)
                        }
                    }
                }
            }
        }
    }

    ///  Validates password if required. If not required, calls completion immediately.
    ///
    /// - Parameters:
    ///   - required Whether the password validation is required.
    ///   - password Password to validate.
    ///   - completion Callback called when the password is valid or validation is not required.
    private func validatePasswordIfRequired(
        required: Bool,
        password: PowerAuthPassword,
        completion: @escaping (Error?) -> Void
    ) {
        if required {
            // `validatePassword` was removed in PowerAuth 2.0. Begin (but do not finish) a
            // password change to validate the current password against the server; without a
            // matching `finishPasswordChange` call this has no side effect.
            api.networking.powerAuth.beginPasswordChange(oldPassword: password) { _, error in
                completion(error)
            }
        } else {
            // Password validation not required
            completion(nil)
        }
    }
    
    /// Verify OTP that user entered as a last step of the verification.
    ///
    /// - Parameters:
    ///   - otp: OTP that user obtained via another channel (usually SMS or email).
    ///   - completion: Callback with the result.
    public func verifyOTP(otp: String, completion: @escaping (Result<Success, Fail>) -> Void) {
        
        D.debug("Verifying OTP - \(otp)")
        
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        api.identityVerification.verifyOTP(processId: processId, otp: otp) { [weak self] result in
            
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            
            result.onSuccess { data in
                if data.verified {
                    D.info("OTP verified")
                    self.markCompleted(.success(.processing(.other)), completion)
                } else {
                    if data.remainingAttempts > 0 && data.expired == false {
                        D.error("OTP not verified. Try again")
                        self.markCompleted(.success(.otp(remainingAttempts: data.remainingAttempts)), completion)
                    } else {
                        D.error("OTP not verified.")
                        self.markCompleted(.failure(.init(.init(reason: .wdo_verification_otpFailed))), completion)
                    }
                }
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    
    /// Request OTP resend.
    ///
    /// Since SMS or emails can fail to deliver, use this to send the OTP again.
    ///
    /// - Parameter completion: Callback with the result.
    public func resendOTP(completion: @escaping (Result<Void, Fail>) -> Void) {
        
        D.debug("Resending verification OTP.")
        
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        api.identityVerification.resendOTP(processId: processId) { [weak self] result in
            
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            
            result.onSuccess {
                D.info("Verification OTP resend success.")
                self.markCompleted(.success(()), completion)
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    
    #if ENABLE_ONBOARDING_DEMO
    /// Demo endpoint available only in Wultra Demo systems.
    ///
    /// If the app is running against our demo server, you can retrieve the OTP without needing to send SMS or emails.
    ///
    /// - Parameters:
    ///  - strategy: Which Endpoint Strategy should be used for the OTP retrieval. For more info, visit the enum inline documentation.
    ///  - completion: Callback with the result.
    public func getOTP(strategy: WDOGetOTPEndpointStrategy = .automaticMock, completion: @escaping (Result<String, Fail>) -> Void) {
        
        D.debug("Retrieving verification OTP via non-production endpoint.")
        
        guard let processId = guardProcessId(completion) else {
            return
        }
        
        api.onboarding.getOTP(strategy: strategy, processId: processId, type: .userVerification) { [weak self] result in
            
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            
            result.onSuccess {
                D.info("Verification OTP retrieved.")
                D.debug("  - \($0)")
                self.markCompleted(.success($0), completion)
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    #endif
    
    // MARK: Public Helper Classes
    
    /// Success result with the next screen/state that should be presented to the user.
    public class Success {

        init(_ state: WDOVerificationState) {
            self.state = state
        }

        /// State of the verification for the app to display.
        public let state: WDOVerificationState
    }

    /// Server-side process data returned alongside the verification state.
    public struct ProcessServerData {
        /// Unique identifier of the verification process.
        public let processId: String
        /// Configured type of the verification process.
        public let processType: String
    }

    /// Result of the `status` call, containing the current verification state and server process data.
    public class StatusResult {

        init(state: WDOVerificationState, serverData: ProcessServerData) {
            self.state = state
            self.serverData = serverData
        }

        /// State of the verification for the app to display.
        public let state: WDOVerificationState
        /// Server-side data associated with this verification process.
        public let serverData: ProcessServerData
    }
    
    /// Error result with cause of the error and state that should be presented (if available).
    ///
    /// Note that state will be filled only when the error indicates state change.
    public class Fail: Error {
        
        /// Cause of the error.
        public let cause: WPNError
        /// State of the verification for app to display. If not available, error screen should be displayed.
        public let state: WDOVerificationState?
        
        init(_ cause: WPNError) {
            self.cause = cause
            switch cause.restApiError?.errorCode {
            case .onboardingFailed:
                state = .endstate(.other, rejectReason: nil)
            case .identityVerificationFailed:
                state = .failed
            case .onboardingLimitReached:
                state = .endstate(.limitReached, rejectReason: nil)
            case .presenceCheckLimitEached, .identityVerificationLimitReached:
                state = .failed
            default:
                state = nil
            }
        }
    }
    
    // MARK: - Internal helper methods

    /// Atomically publishes a new verification state and notifies `delegate` outside `flow`'s lock.
    ///
    /// - Parameters:
    ///   - state: New verification state to store and report.
    ///   - snapshot: When provided, the update is rejected (`false`) if `generation` has moved on.
    ///   - forceInvalidation: Forces a generation bump even when `.scanDocument` keeps the same pending document type.
    /// - Returns: `true` if the state was applied, `false` if rejected as stale.
    @discardableResult
    internal func recordStateUpdate(
        _ state: WDOVerificationState,
        ifCurrent snapshot: VerificationStateSnapshot? = nil,
        ifProcessCurrent processSnapshot: VerificationStateSnapshot? = nil,
        forceInvalidation: Bool = false
    ) -> Bool {
        guard flow.updateState(
            state,
            ifCurrent: snapshot,
            ifProcessCurrent: processSnapshot,
            forceInvalidation: forceInvalidation
        ) else {
            return false
        }
        delegate?.verificationStatusChanged(self, status: state)
        return true
    }

    // MARK: - Private helper methods

    /// Clears cached scan progress and invalidates `flow` if `processId` is still the active process.
    @discardableResult
    private func resetFlow(for processId: String, clearStatus: Bool) -> Bool {
        guard flow.reset(for: processId, clearStatus: clearStatus) else {
            return false
        }
        WDOVerificationScanProcess.clearCache(for: processId)
        return true
    }
    
    /// Function that starts the verification process on the server.
    /// Must be called once user accepted consent (if required).
    private func startProcess(
        processId: String,
        completion: @escaping (Result<Success, Fail>) -> Void
    ) {
        self.api.identityVerification.start(processId: processId) { [weak self] startResult in
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            startResult.onSuccess {
                D.info("Verification process started")
                WDOVerificationScanProcess.clearCache(for: processId) // we just started the process, so just clear the cache
                self.markCompleted(.success(.documentsToScanSelect), completion)
            }.onError {
                D.error($0)
                self.markCompleted($0, completion)
            }
        }
    }
    
    private func guardProcessId<T>(_ completion: (Result<T, Fail>) -> Void) -> String? {
        guard let processId = flow.processId else {
            D.error("Process id not available - did you start the verification process and fetched the status?")
            markCompleted(.failure(.init(.init(reason: .wdo_verification_missingStatus))), completion)
            return nil
        }
        return processId
    }
    
    /// Resolve the failure without publishing it. An integrated flow may have ended during the activation check.
    func resolveFailure(_ error: WPNError, completion: @escaping (Fail, PowerAuthActivationStatus?) -> Void) {
        if error.networkIsNotReachable && error.restApiError?.errorCode != .authenticationFailure {
            completion(Fail(error), nil)
            return
        }
        api.networking.powerAuth.fetchActivationStatus { status, _ in
            if let status, status.state != .active {
                completion(Fail(.wrap(.wdo_verification_activationNotActive, error)), status)
            } else {
                completion(Fail(error), nil)
            }
        }
    }

    /// Resolves a networking failure against PowerAuth activation status and publishes it unless the snapshot guard is stale.
    private func markCompleted<T>(
        _ error: WPNError,
        ifCurrent snapshot: VerificationStateSnapshot? = nil,
        ifProcessCurrent processSnapshot: VerificationStateSnapshot? = nil,
        _ completion: @escaping (Result<T, Fail>) -> Void
    ) {
        resolveFailure(error) { [weak self] failure, status in
            guard let self else {
                completion(.failure(.init(.init(reason: .unknown))))
                return
            }
            if let snapshot, !self.flow.isCurrent(snapshot) {
                completion(.failure(.init(.init(reason: .canceled))))
                return
            }
            if let processSnapshot, !self.flow.isProcessCurrent(processSnapshot) {
                completion(.failure(.init(.init(reason: .canceled))))
                return
            }
            D.error(failure.cause)
            if let status {
                self.delegate?.powerAuthActivationStatusChanged(self, status: status)
            }
            self.markCompleted(.failure(failure), ifCurrent: snapshot, ifProcessCurrent: processSnapshot, completion)
        }
    }
    
    /// Publishes any state carried by `result` and invokes `completion`.
    /// When a snapshot guard is provided and no longer current, suppresses state publication and fails with `.canceled`.
    private func markCompleted<T>(
        _ result: Result<T, Fail>,
        ifCurrent snapshot: VerificationStateSnapshot? = nil,
        ifProcessCurrent processSnapshot: VerificationStateSnapshot? = nil,
        forceInvalidation: Bool = false,
        _ completion: (Result<T, Fail>) -> Void
    ) {
        if let state = (result.success as? Success)?.state ?? (result.success as? StatusResult)?.state ?? result.error?.state {
            guard recordStateUpdate(state, ifCurrent: snapshot, ifProcessCurrent: processSnapshot, forceInvalidation: forceInvalidation) else {
                completion(.failure(.init(.init(reason: .canceled))))
                return
            }
        } else if (snapshot != nil && !flow.isCurrent(snapshot!)) || (processSnapshot != nil && !flow.isProcessCurrent(processSnapshot!)) {
            completion(.failure(.init(.init(reason: .canceled))))
            return
        }
        completion(result)
    }
}

// MARK: - Other public APIs

/// Delegate of the Onboarding Verification Service that can listen on Verification Status and PowerAuth Status changes.
public protocol WDOVerificationServiceDelegate: AnyObject {
    /// Called when PowerAuth activation status changed.
    ///
    /// Note that this happens only when error is returned in some of the Verification endpoints and this error indicates PowerAuth status change. For
    /// example when the service finds out during the API call that the PowerAuth activation was removed or blocked on the server
    func powerAuthActivationStatusChanged(_ sender: WDOVerificationService, status: PowerAuthActivationStatus)
    
    /// Called when state of the verification has changed.
    func verificationStatusChanged(_ sender: WDOVerificationService, status: WDOVerificationState)
}

public extension WPNErrorReason {
    /// Powerauth instance is not active. Verification can only happen when the user already activated the PowerAuth instance.
    static let wdo_verification_activationNotActive = WPNErrorReason(rawValue: "wdo_verification_activationNotActive")
    /// Wultra Digital Onboarding verification status is unknown. Please make sure that the status was at least once successfully fetched before calling any other method
    static let wdo_verification_missingStatus = WPNErrorReason(rawValue: "wdo_verification_missingStatus")
    /// Wultra Digital Onboarding OTP failed to verify.
    static let wdo_verification_otpFailed = WPNErrorReason(rawValue: "wdo_verification_otpFailed")
    /// Failed to validate password when finishing activation
    static let wdo_password_invalid = WPNErrorReason(rawValue: "wdo_password_invalid")
    /// Failed to create activation during the activation finish
    static let wdo_activation_failed = WPNErrorReason(rawValue: "wdo_activation_failed")
    /// Cannot finish the activation - given powerauth instance cannot start activation
    static let wdo_cannot_activate = WPNErrorReason(rawValue: "wdo_cannot_activate")
}

// MARK: - Private extensions and other

private extension Result where Success == WDOVerificationService.Success, Failure == WDOVerificationService.Fail {
    static func success(_ nextStep: WDOVerificationState) -> Self {
        return .success(WDOVerificationService.Success(nextStep))
    }
}

// Internal status that works as a translation layer between server API and SDK API
enum VerificationStatus: CustomStringConvertible {
    
    enum Reason: CustomStringConvertible {
        case unknown
        case documentUpload
        case documentVerification
        case documentAccepted
        case documentsCrossVerification
        case clientVerification
        case clientAccepted
        case onboardingApproval
        case verifyingPresence
        
        var description: String {
            return switch self {
            case .unknown: "unknown"
            case .documentUpload: "documentUpload"
            case .documentVerification: "documentVerification"
            case .documentAccepted: "documentAccepted"
            case .documentsCrossVerification: "documentsCrossVerification"
            case .clientVerification: "clientVerification"
            case .clientAccepted: "clientAccepted"
            case .verifyingPresence: "verifyingPresence"
            case .onboardingApproval: "onboardingApproval"
            }
        }
    }
    
    case intro(consentRequired: Bool)
    case documentScan
    case statusCheck(_ reason: Reason)
    case presenceCheck
    case otp
    case activationFinish
    case failed
    case rejected
    case success
    
    // Translation from server status to phone status.
    static func from(status response: IdentityStatusResponse) throws -> VerificationStatus {
        let consentRequired = response.consentRequired ?? true // on native platforms we assume consent to be required by default
        switch (response.phase, response.status) {
        case (nil, .notInitialized):                      return .intro(consentRequired: consentRequired)
        case (nil, .failed):                              return .failed
        case (.documentUpload, .inProgress):              return .documentScan
        case (.documentUpload, .verificationPending):     return .statusCheck(.documentVerification)
        case (.documentUpload, .failed):                  return .failed
        case (.documentVerification, .accepted):          return .statusCheck(.documentAccepted)
        case (.documentVerification, .inProgress):        return .statusCheck(.documentVerification)
        case (.documentVerification, .failed):            return .failed
        case (.documentVerification, .rejected):          return .rejected
        case (.documentVerificationFinal, .accepted):     return .statusCheck(.documentsCrossVerification)
        case (.documentVerificationFinal, .inProgress):   return .statusCheck(.documentsCrossVerification)
        case (.documentVerificationFinal, .failed):       return .failed
        case (.documentVerificationFinal, .rejected):     return .rejected
        case (.clientEvaluation, .inProgress):            return .statusCheck(.clientVerification)
        case (.clientEvaluation, .accepted):              return .statusCheck(.clientAccepted)
        case (.clientEvaluation, .rejected):              return .rejected
        case (.clientEvaluation, .failed):                return .failed
        case (.presenceCheck, .notInitialized):           return .presenceCheck
        case (.presenceCheck, .inProgress):               return .presenceCheck
        case (.presenceCheck, .verificationPending):      return .statusCheck(.verifyingPresence)
        case (.presenceCheck, .failed):                   return .failed
        case (.presenceCheck, .rejected):                 return .rejected
        case (.otp, .verificationPending):                return .otp
        case (.onboardingApproval, .rejected):            return .rejected
        case (.onboardingApproval, .failed):              return .failed
        case (.onboardingApproval, .accepted):            return .statusCheck(.onboardingApproval)
        case (.onboardingApproval, .inProgress):          return .statusCheck(.onboardingApproval)
        case (.onboardingApproval, .verificationPending): return .statusCheck(.onboardingApproval)
        case (.onboardingApproval, .notInitialized):      return .statusCheck(.onboardingApproval)
        case (.activationFinish, _):                      return .activationFinish // special case where we dont care about the status...
        case (.completed, .accepted):                     return .success
        case (.completed, .failed):                       return .failed
        case (.completed, .rejected):                     return .rejected
        default:
            throw WPNError(
                reason: WPNErrorReason.unknown,
                error: WDOError(message: "Unknown phase/status combo: \(response.phase?.rawValue ?? "nil"), \(response.status.rawValue)")
            )
        }
    }
    
    var description: String {
        let name = switch self {
        case .intro(let consentRequired): "intro(consentRequired: \(consentRequired))"
        case .documentScan: "documentScan"
        case .statusCheck(let reason): "statusCheck(\(reason)"
        case .presenceCheck: "presenceCheck"
        case .otp: "otp"
        case .failed: "failed"
        case .rejected: "rejected"
        case .success: "success"
        case .activationFinish: "activationFinish"
        }
        return "VerificationStatus.\(name)"
    }
}

// -- MARK: Async API

public extension WDOVerificationService {
    
    /// Status of the verification.
    ///
    ///  - returns: `StatusResult` containing the current verification state and server process data.
    ///  - throws: `WDOVerificationService.Fail`
    func status() async throws -> StatusResult {
        return try await withCheckedThrowingContinuation { cont in
            status { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Starts a Re-KYC (re-verification) process for an already active PowerAuth instance.
    ///
    /// This automatically fetches the verification status after a successful start, same as `status()`
    /// would, so the returned result can be used directly to display the next state (usually `intro`).
    ///
    /// - Parameters:
    ///   - additionalData: Custom additional data object passed to the server together with the Re-KYC start request.
    ///   - processType: The process type identification. If not specified, the default process type will be used.
    ///  - returns: `StatusResult` containing the current verification state and server process data.
    ///  - throws: `WDOVerificationService.Fail`
    func startReVerification<T: Encodable>(additionalData: T, processType: String? = nil) async throws -> StatusResult {
        return try await withCheckedThrowingContinuation { cont in
            startReVerification(additionalData: additionalData, processType: processType) { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Starts a Re-KYC (re-verification) process for an already active PowerAuth instance.
    ///
    /// This automatically fetches the verification status after a successful start, same as `status()`
    /// would, so the returned result can be used directly to display the next state (usually `intro`).
    ///
    /// - Parameters:
    ///   - processType: The process type identification. If not specified, the default process type will be used.
    ///  - returns: `StatusResult` containing the current verification state and server process data.
    ///  - throws: `WDOVerificationService.Fail`
    func startReVerification(processType: String? = nil) async throws -> StatusResult {
        return try await startReVerification(additionalData: DefaultReVerificationData(), processType: processType)
    }
    
    /// Returns consent text for the user to approve. The content of the text depends on the server configuration and might be plain text or HTML.
    ///
    /// Consent text explains how the service will handle his document photos or selfie scans.
    ///
    ///  - returns: String with HTML or plain text consent.
    ///  - throws: `WDOVerificationService.Fail`
    func getConsent() async throws -> String {
        return try await withCheckedThrowingContinuation { cont in
            getConsent { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Start the identity verification after the user approved the consent (if required)
    ///
    /// - Parameters:
    ///   - consentApprovedByUser: Response of the user to the consent.
    ///
    ///  - returns: Success with "next state" to show
    ///  - throws: `WDOVerificationService.Fail`
    func start(consentApprovedByUser: ConsentResponse) async throws -> Success {
        return try await withCheckedThrowingContinuation { cont in
            start(consentApprovedByUser: consentApprovedByUser) { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Set which documents will be scanned.
    ///
    /// Note that this needs to be in sync with what the server expects based on the configuration.
    ///
    /// - Parameters:
    ///   - types: Types of documents to scan.
    ///
    ///  - returns: Success with "next state" to show
    ///  - throws: `WDOVerificationService.Fail`
    func documentsSetSelectedTypes(types: [WDODocumentType]) async throws -> Success {
        return try await withCheckedThrowingContinuation { cont in
            documentsSetSelectedTypes(types: types) { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Upload document files to the server. The order of the documents is up to you. Make sure that uploaded documents are a reasonable size so you're not uploading large files.
    ///
    /// If you're uploading the same document file again, you need to include the `originalDocumentId` otherwise it will be rejected by the server.
    ///
    /// - Parameters:
    ///   - files: Document files to upload.
    ///   - progressCallback: Upload progress callback.
    ///
    ///  - returns: Success with "next state" to show
    ///  - throws: `WDOVerificationService.Fail`
    func documentsSubmit(files: [WDODocumentFile], progressCallback: ((Double) -> Void)? = nil) async throws -> Success {
        return try await withCheckedThrowingContinuation { cont in
            documentsSubmit(
                files: files,
                progressCallback: progressCallback ?? { _ in }
            ) { result in
                cont.resume(with: result)
            }
        }
    }
    
    // Used internally by `startPresenceCheck` (and by tests).
    internal func presenceCheckInit(processId: String) async throws -> [String: Any] {
        return try await withCheckedThrowingContinuation { cont in
            presenceCheckInit(processId: processId) { result in
                cont.resume(with: result)
            }
        }
    }
    
    // Used internally by `startPresenceCheck` (and by tests).
    internal func presenceCheckSubmit(processId: String) async throws -> Success {
        return try await withCheckedThrowingContinuation { cont in
            presenceCheckSubmit(processId: processId) { result in
                cont.resume(with: result)
            }
        }
    }
    
    #if !ENABLE_LIVENESS_VERIFICATION
    /// Initiates the presence check. This returns attributes that are needed to start the 3rd party SDK (if needed).
    ///
    ///  - returns: Map of attributes required for presence check init.
    ///  - throws: `WDOVerificationService.Fail`
    func presenceCheckInit() async throws -> [String: Any] {
        return try await withCheckedThrowingContinuation { cont in
            presenceCheckInit { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Call when presence check was finished in the 3rd party SDK.
    ///
    ///  - returns: Success with "next state" to show
    ///  - throws: `WDOVerificationService.Fail`
    func presenceCheckSubmit() async throws -> Success {
        return try await withCheckedThrowingContinuation { cont in
            presenceCheckSubmit { result in
                cont.resume(with: result)
            }
        }
    }
    #endif
    
    /// Verification restart. When successfully called, intro screen should be presented.
    ///
    ///  - returns: Success with "next state" to show
    ///  - throws: `WDOVerificationService.Fail`
    func restartVerification() async throws -> Success {
        return try await withCheckedThrowingContinuation { cont in
            restartVerification { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Cancel the whole activation/verification. After this it's no longer possible to call any API of this library, and PowerAuth activation should be removed, and activation started again.
    ///
    ///  - throws: `WDOVerificationService.Fail`
    func cancelWholeProcess() async throws {
        return try await withCheckedThrowingContinuation { cont in
            cancelWholeProcess { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Finishes verification by creating a new PowerAuth activation on a given `newPowerAuthInstance`.
    ///
    /// Needs to be called when `activationFinish` next step is returned from the `status()` call.
    ///
    /// The method verifies that the provided `password` is the same as used in the original activation
    /// (if `validatePassword` is set to `true`), then it calls the server API to finish
    /// the verification and obtain the activation code for the new activation. Finally, it creates
    /// a new activation on the `newPowerAuthInstance` using the obtained activation code and persists it
    /// with the provided `newPassword`.
    ///
    /// After successful completion, the original PowerAuth instance becomes invalid (`removed` state) and cannot be used anymore.
    ///
    /// - Parameters:
    ///   - newPowerAuthInstance PowerAuth instance where to create new activation. This instance must not have an existing activation.
    ///   - newActivationName Name of the new activation to be created on `newPowerAuthInstance`.
    ///   - newPassword Password to protect the new activation. In case `validatePassword` is `true`, this password must match the password of the original activation.
    ///   - validatePassword If set to `true`, the method verifies that the provided `newPassword` matches the password of the original activation.
    ///   - userIdentification Optional user identification object to be sent to the server during the finish activation process.
    ///
    ///  - returns: Success with "next state" to show
    ///  - throws: `WDOVerificationService.Fail`
    func finishActivation(
        newPowerAuthInstance: PowerAuthSDK,
        newActivationName: String,
        newPassword: PowerAuthPassword,
        validatePassword: Bool,
        userIdentification: Encodable?
    ) async throws -> Success {
        return try await withCheckedThrowingContinuation { cont in
            finishActivation(
                newPowerAuthInstance: newPowerAuthInstance,
                newActivationName: newActivationName,
                newPassword: newPassword,
                validatePassword: validatePassword,
                userIdentification: userIdentification
            ) { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Verify OTP that user entered as a last step of the verification.
    ///
    /// - Parameters:
    ///   - otp: OTP that user obtained via another channel (usually SMS or email).
    ///
    ///  - returns: Success with "next state" to show
    ///  - throws: `WDOVerificationService.Fail`
    func verifyOTP(otp: String) async throws -> Success {
        return try await withCheckedThrowingContinuation { cont in
            verifyOTP(otp: otp) { result in
                cont.resume(with: result)
            }
        }
    }
    
    /// Request OTP resend.
    ///
    /// Since SMS or emails can fail to deliver, use this to send the OTP again.
    ///
    ///  - throws: `WDOVerificationService.Fail`
    func resendOTP() async throws {
        return try await withCheckedThrowingContinuation { cont in
            resendOTP { result in
                cont.resume(with: result)
            }
        }
    }
    
    #if ENABLE_ONBOARDING_DEMO
    /// Demo endpoint available only in Wultra Demo systems.
    ///
    /// If the app is running against our demo server, you can retrieve the OTP without needing to send SMS or emails.
    ///
    ///  - returns: OTP
    ///  - throws: `WDOVerificationService.Fail`
    func getOTP(strategy: WDOGetOTPEndpointStrategy) async throws -> String {
        return try await withCheckedThrowingContinuation { cont in
            getOTP(strategy: strategy) { result in
                cont.resume(with: result)
            }
        }
    }
    #endif
}
