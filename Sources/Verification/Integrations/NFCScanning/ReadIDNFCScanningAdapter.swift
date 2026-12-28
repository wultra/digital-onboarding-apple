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
internal import ReadID_UI
import UIKit

/// Credentials parsed from `/api/identity/document/init-sdk` for starting an NFC scan session.
internal struct NFCScanSessionCredentials: Equatable {
    let oauthToken: String
    let opaqueID: String
    let baseUrl: URL
}

/// Successful result produced by the NFC scanning adapter.
internal struct NFCScanAdapterSuccess: Equatable {
    /// Provider session ID sent to `/api/identity/document/verify` as `providerSessionId`.
    let sessionId: String
    /// Optional ISO 3166-1 alpha-3 issuing country code (`[A-Z]{3}`).
    let country: String?
}

/// Result returned by an `NFCScanningAdapter` run.
internal enum NFCScanAdapterResult {
    case success(NFCScanAdapterSuccess)
    case userCancelled
    case failure(WDONFCScanError)
}

/// Internal seam abstracting the ReadID SDK so verification orchestration can be unit-tested without vendor hardware or UI.
@MainActor
internal protocol NFCScanningAdapter: AnyObject {
    var isNFCSupported: Bool { get }
    var isVendorSessionActive: Bool { get }

    func runScan(
        from presenter: UIViewController,
        credentials: NFCScanSessionCredentials,
        documentType: WDODocumentType,
        configuration: WDONFCScanConfiguration
    ) async throws -> NFCScanAdapterResult
}

/// Production adapter backed by Signicat `ReadID_UI`.
@MainActor
internal final class ReadIDNFCScanningAdapter: NFCScanningAdapter {

    internal typealias IdentifyLauncher = @MainActor (
        _ presenter: UIViewController,
        _ presentationStyle: WDONFCScanConfiguration.PresentationStyle,
        _ flow: NFCWithAccessControlFlow,
        _ isCancelled: @escaping @MainActor () -> Bool,
        _ completion: @escaping @MainActor @Sendable (NFCScanAdapterResult) -> Void
    ) throws -> Void

    private var activeSessionId: UUID?

    /// Indicates whether a ReadID UI session is currently active on screen.
    internal var isVendorSessionActive: Bool {
        activeSessionId != nil
    }

    internal var identifyLauncher: IdentifyLauncher = { presenter, presentationStyle, flow, isCancelled, completion in
        guard let baseURL = URL(string: flow.baseUrl),
              let oauthToken = flow.oauthToken else {
            throw WDONFCScanError(reason: .invalidConfiguration)
        }

        let navigationController: UINavigationController?
        if case .push = presentationStyle {
            guard let nav = (presenter as? UINavigationController) ?? presenter.navigationController else {
                throw WDONFCScanError(
                    reason: .invalidConfiguration,
                    originalError: WDOError(message: "Push presentation requires a UINavigationController.")
                )
            }
            navigationController = nav
        } else {
            navigationController = nil
        }

        let connectorConfig: ConnectorConfiguration
        do {
            if let alePins = flow.applicationLevelEncryptionPins, !alePins.isEmpty {
                connectorConfig = try ConnectorConfiguration(
                    baseURL: baseURL,
                    oAuthToken: oauthToken,
                    applicationLevelEncryptionPins: alePins
                )
            } else {
                connectorConfig = ConnectorConfiguration(
                    baseURL: baseURL,
                    oAuthToken: oauthToken
                )
            }
        } catch {
            throw WDONFCScanError(reason: .invalidConfiguration, originalError: error)
        }

        ReadIDSession.newSession(connectorConfiguration: connectorConfig) { session, error in
            Task { @MainActor in
                // Skip presenting the scanner UI if the task was cancelled while creating the session.
                guard !isCancelled() else {
                    completion(.userCancelled)
                    return
                }
                guard let session, error == nil else {
                    D.error("ReadIDSession.newSession failed: \(String(describing: error))")
                    completion(.failure(WDONFCScanError(
                        reason: .vendorError,
                        originalError: error ?? WDOError(message: "Failed to create NFC scanning session.")
                    )))
                    return
                }

                session.opaqueId = flow.opaqueID
                flow.readIDSession = session
                let precreatedSessionId = session.sessionId
                D.debug("ReadID session created.")

                let handler: (ReadIDResult) -> Void = { result in
                    Task { @MainActor in
                        completion(ReadIDNFCScanningAdapter.mapReadIDResult(
                            result,
                            fallbackSessionId: precreatedSessionId
                        ))
                    }
                }

                do {
                    switch presentationStyle {
                    case .modal(let modalStyle):
                        try ReadIDUI.identify(
                            from: presenter,
                            modalPresentationStyle: modalStyle,
                            flow: flow,
                            handler: handler
                        )
                    case .push(let lastViewController):
                        guard let navigationController else {
                            completion(.failure(WDONFCScanError(reason: .invalidConfiguration)))
                            return
                        }
                        try ReadIDUI.identify(
                            on: navigationController,
                            lastViewController: lastViewController,
                            flow: flow,
                            handler: handler
                        )
                    }
                } catch let error as ReadIDError {
                    completion(.failure(ReadIDNFCScanningAdapter.mapReadIDError(error)))
                } catch let error as WDONFCScanError {
                    completion(.failure(error))
                } catch {
                    completion(.failure(WDONFCScanError(reason: .vendorError, originalError: error)))
                }
            }
        }
    }

    var isNFCSupported: Bool {
        ReadIDUI.isInternalNFCSupported
    }

    func runScan(
        from presenter: UIViewController,
        credentials: NFCScanSessionCredentials,
        documentType: WDODocumentType,
        configuration: WDONFCScanConfiguration
    ) async throws -> NFCScanAdapterResult {
        guard !isVendorSessionActive else {
            throw WDONFCScanError(reason: .alreadyInProgress)
        }
        try Task.checkCancellation()

        let flow = Self.buildFlow(
            credentials: credentials,
            documentType: documentType,
            configuration: configuration
        )

        let sessionId = UUID()
        let cancelOperation = BlockOperation {}
        return try await CancellableAsyncOperation.run { done in
            // ReadID has no API to dismiss the UI once presented. Only its own callback releases `activeSessionId`,
            // while `cancelOperation` prevents presenting the UI if cancelled before `newSession` completes.
            activeSessionId = sessionId
            do {
                let isCancelled: @MainActor () -> Bool = { cancelOperation.isCancelled }
                try identifyLauncher(presenter, configuration.presentationStyle, flow, isCancelled) { [weak self] result in
                    if self?.activeSessionId == sessionId { self?.activeSessionId = nil }
                    done(result)
                }
            } catch {
                activeSessionId = nil
                if let error = error as? ReadIDError { throw Self.mapReadIDError(error) }
                if let error = error as? WDONFCScanError { throw error }
                throw WDONFCScanError(reason: .vendorError)
            }
            return cancelOperation
        }
    }

    // MARK: - Flow Construction

    internal static func buildFlow(
        credentials: NFCScanSessionCredentials,
        documentType: WDODocumentType,
        configuration: WDONFCScanConfiguration
    ) -> NFCWithAccessControlFlow {
        let flow = NFCWithAccessControlFlow()
        flow.baseUrl = credentials.baseUrl.absoluteString
        flow.oauthToken = credentials.oauthToken
        flow.opaqueID = credentials.opaqueID

        applyOptions(configuration.options, documentType: documentType, to: flow)
        applyUIResources(configuration.uiResources, to: flow.uiResources)
        return flow
    }

    internal static func defaultAllowedDocumentTypes(for documentType: WDODocumentType) -> [WDONFCScanConfiguration.DocumentType]? {
        switch documentType.uppercased() {
        case "PASSPORT":
            return [.passport]
        case "ID_CARD":
            return [.identityCardTD1, .identityCardTD2, .cnis]
        default:
            return nil
        }
    }

    private static func applyOptions(
        _ options: WDONFCScanConfiguration.Options,
        documentType: WDODocumentType,
        to flow: NFCWithAccessControlFlow
    ) {
        // Common Flow settings
        if let language = options.language { flow.language = language }
        if let screenOrientation = options.screenOrientation { flow.screenOrientation = mapScreenOrientation(screenOrientation) }
        if let backgroundTimeout = options.backgroundTimeout { flow.backgroundTimeout = backgroundTimeout }
        if let dateFormat = options.dateFormat { flow.dateFormat = mapDateFormat(dateFormat) }
        if let dateSeparator = options.dateSeparator { flow.dateSeparator = mapDateSeparator(dateSeparator) }
        if let shouldMaskPersonalData = options.shouldMaskPersonalData { flow.shouldMaskPersonalData = shouldMaskPersonalData }
        if let shouldOnlyShowInstructionsOnFirstUse = options.shouldOnlyShowInstructionsOnFirstUse {
            flow.shouldOnlyShowInstructionsOnFirstUse = shouldOnlyShowInstructionsOnFirstUse
        }
        if let shouldAskDismissConfirmation = options.shouldAskDismissConfirmation {
            flow.shouldAskDismissConfirmation = shouldAskDismissConfirmation
        }
        if let instructionsPlayCount = options.instructionsPlayCount { flow.instructionsPlayCount = instructionsPlayCount }
        if let shouldUsePinning = options.shouldUsePinning { flow.shouldUsePinning = shouldUsePinning }
        if let tlsPins = options.tlsPins { flow.tlsPins = tlsPins }
        if let alePins = options.applicationLevelEncryptionPins { flow.applicationLevelEncryptionPins = alePins }
        if let shouldLogToConsole = options.shouldLogToConsole { flow.shouldLogToConsole = shouldLogToConsole }

        // NFC settings
        flow.shouldShowNFCResult = options.shouldShowNFCResult
        if let nfcConfig = options.nfcResultScreenConfiguration {
            if let value = nfcConfig.shouldShowFaceImage { flow.nfcResultScreenConfiguration.shouldShowFaceImage = value }
            if let value = nfcConfig.shouldShowSignatureImage { flow.nfcResultScreenConfiguration.shouldShowSignatureImage = value }
            if let value = nfcConfig.nfcResultDataMode { flow.nfcResultScreenConfiguration.nfcResultDataMode = mapNFCResultDataMode(value) }
            if let value = nfcConfig.shouldShowVerificationResult { flow.nfcResultScreenConfiguration.shouldShowVerificationResult = value }
            if let value = nfcConfig.shouldShowSecurityResult { flow.nfcResultScreenConfiguration.shouldShowSecurityResult = value }
        }
        if let shouldReadImages = options.shouldReadImages { flow.shouldReadImages = shouldReadImages }
        if let allowSkip = options.allowSkipReadingAfterAttempts { flow.allowSkipReadingAfterAttempts = allowSkip }
        if let accessControl = options.accessControlOption { flow.accessControlOption = mapAccessControlOption(accessControl) }
        if let apdu = options.extendedLengthAPDUPreference { flow.extendedLengthAPDUPreference = mapExtendedLengthAPDU(apdu) }
        if let allowResume = options.allowResumeNFCReading { flow.allowResumeNFCReading = allowResume }
        if let dataGroups = options.allowedDataGroupsToRead { flow.allowedDataGroupsToRead = dataGroups.map(mapDataGroup) }
        if let showCarousel = options.shouldShowInstructionCarousel { flow.shouldShowInstructionCarousel = showCarousel }

        // VIZ settings
        let resolvedDocumentTypes = options.allowedDocumentTypes ?? defaultAllowedDocumentTypes(for: documentType)
        if let resolvedDocumentTypes {
            flow.allowedDocumentTypes = resolvedDocumentTypes.map(mapDocumentType)
        }
        if let showSelection = options.shouldShowDocumentSelection { flow.shouldShowDocumentSelection = showSelection }
        if let showTorch = options.shouldShowTorchButton { flow.shouldShowTorchButton = showTorch }
        if let playShutter = options.shouldPlayShutterSound { flow.shouldPlayShutterSound = playShutter }
        if let timeout = options.vizCaptureTimeout { flow.vizCaptureTimeout = timeout }
        if let requirePersonalNumber = options.shouldRequirePersonalNumber { flow.shouldRequirePersonalNumber = requirePersonalNumber }
        if let showVIZConfirm = options.shouldShowVIZConfirmation { flow.shouldShowVIZConfirmation = showVIZConfirm }
        if let vizConfirm = options.vizConfirmationScreenConfiguration {
            if let value = vizConfirm.shouldShowFaceImage { flow.vizConfirmationScreenConfiguration.shouldShowFaceImage = value }
            if let value = vizConfirm.shouldShowQRCodeImage { flow.vizConfirmationScreenConfiguration.shouldShowQRCodeImage = value }
        }
        if let showVIZResult = options.shouldShowVIZResult { flow.shouldShowVIZResult = showVIZResult }
        if let vizResult = options.vizResultScreenConfiguration {
            if let value = vizResult.shouldShowVIZImage { flow.vizResultScreenConfiguration.shouldShowVIZImage = value }
            if let value = vizResult.shouldShowFaceImage { flow.vizResultScreenConfiguration.shouldShowFaceImage = value }
            if let value = vizResult.shouldShowQRCodeImage { flow.vizResultScreenConfiguration.shouldShowQRCodeImage = value }
            if let value = vizResult.shouldShowQRCodeValue { flow.vizResultScreenConfiguration.shouldShowQRCodeValue = value }
            if let value = vizResult.shouldShowMRZImage { flow.vizResultScreenConfiguration.shouldShowMRZImage = value }
            if let value = vizResult.shouldShowMRZText { flow.vizResultScreenConfiguration.shouldShowMRZText = value }
            if let value = vizResult.shouldShowMRZFieldImages { flow.vizResultScreenConfiguration.shouldShowMRZFieldImages = value }
            if let value = vizResult.vizResultDataMode { flow.vizResultScreenConfiguration.vizResultDataMode = mapVIZResultDataMode(value) }
            if let value = vizResult.shouldShowVIZPerformanceResult { flow.vizResultScreenConfiguration.shouldShowVIZPerformanceResult = value }
        }

        // Access Control flow settings
        if let manualInput = options.manualInputMode { flow.manualInputMode = mapManualInputMode(manualInput) }
        if let commitWithoutNFC = options.shouldCommitSessionWithoutNFC { flow.shouldCommitSessionWithoutNFC = commitWithoutNFC }
    }

    private static func applyUIResources(
        _ config: WDONFCScanConfiguration.UIResources,
        to target: ReadID_UI.UIResources
    ) {
        if let customBundle = config.customBundle { target.customBundle = customBundle }
        if let customStringTableName = config.customStringTableName { target.customStringTableName = customStringTableName }

        for (key, color) in config.colors {
            target.set(mapColorKey(key), uiColor: color)
        }
        for (key, image) in config.images {
            target.set(mapImageKey(key), image: image)
        }

        if let value = config.isDynamicTypeEnabled { target.isDynamicTypeEnabled = value }
        if let value = config.textSize { target.textSize = value }
        if let value = config.sectionHeaderTextSize { target.sectionHeaderTextSize = value }
        if let value = config.sectionHeaderFont { target.sectionHeaderFont = value }
        if let value = config.rowLabelTextSize { target.rowLabelTextSize = value }
        if let value = config.rowLabelFont { target.rowLabelFont = value }
        if let value = config.textFont { target.textFont = value }
        if let value = config.buttonFont { target.buttonFont = value }
        if let value = config.textFieldFont { target.textFieldFont = value }
        if let value = config.titleFont { target.titleFont = value }

        if let value = config.buttonHeight { target.buttonHeight = value }
        if let value = config.buttonWidth { target.buttonWidth = value }
        if let value = config.buttonCornerRadius { target.buttonCornerRadius = value }
        if let value = config.buttonTextSize { target.buttonTextSize = value }
        if let value = config.buttonTextWeight { target.buttonTextWeight = value }
        if let value = config.buttonStrokeWidth { target.buttonStrokeWidth = value }
        if let value = config.buttonContentInsets { target.buttonContentInsets = value }
        if let value = config.buttonIconSize { target.buttonIconSize = value }
        if let value = config.buttonConfigurationTransformer { target.buttonConfigurationTransformer = value }
        if let value = config.wireframeStrokeWidth { target.wireframeStrokeWidth = value }

        if let value = config.margin { target.margin = value }
        if let value = config.marginTop { target.marginTop = value }
        if let value = config.marginTopLandscape { target.marginTopLandscape = value }
        if let value = config.marginBottom { target.marginBottom = value }
        if let value = config.marginBottomLandscape { target.marginBottomLandscape = value }
        if let value = config.titleBodySpacing { target.titleBodySpacing = value }
        if let value = config.titleBodySpacingLandscape { target.titleBodySpacingLandscape = value }
        if let value = config.spacing { target.spacing = value }
        if let value = config.spacingLandscape { target.spacingLandscape = value }
        if let value = config.buttonSpacing { target.buttonSpacing = value }
        if let value = config.buttonSpacingLandscape { target.buttonSpacingLandscape = value }
        if let value = config.contentButtonSpacing { target.contentButtonSpacing = value }
        if let value = config.contentButtonSpacingLandscape { target.contentButtonSpacingLandscape = value }

        if let replay = config.animationReplayButtonConfig {
            target.readIDAnimationReplayButtonConfig = .init(
                paddingVertical: replay.paddingVertical,
                paddingHorizontal: replay.paddingHorizontal,
                cornerRadius: replay.cornerRadius
            )
        }
    }

    // MARK: - Result & Error Mapping

    private static func mapReadIDResult(
        _ result: ReadIDResult,
        fallbackSessionId: String? = nil
    ) -> NFCScanAdapterResult {
        switch result {
        case .success(let data):
            let readIDSession: ReadIDSession?
            let vizResult: (any VIZResult)?

            switch data {
            case .VIZNFC(let viz, let nfc):
                D.debug("ReadID result: .success(.VIZNFC), nfcSession=\(nfc.readIDSession != nil), vizSession=\(viz.readIDSession != nil)")
                readIDSession = nfc.readIDSession ?? viz.readIDSession
                vizResult = viz
            case .NFCOnly(let nfc):
                D.debug("ReadID result: .success(.NFCOnly), nfcSession=\(nfc.readIDSession != nil)")
                readIDSession = nfc.readIDSession
                vizResult = nil
            case .VIZOnly(let viz):
                D.debug("ReadID result: .success(.VIZOnly), vizSession=\(viz.readIDSession != nil)")
                readIDSession = viz.readIDSession
                vizResult = viz
            @unknown default:
                D.error("ReadID result: .success(unknown payload)")
                return .failure(WDONFCScanError(
                    reason: .vendorError,
                    originalError: WDOError(message: "Unsupported NFC scan result payload.")
                ))
            }

            // Do NOT call readIDSession.finish() on mobile: Wultra enrollment-server owns
            // finishSession() + getSession() synchronously during POST /api/identity/document/verify.
            let candidates = [readIDSession?.sessionId, fallbackSessionId].compactMap { $0 }
            guard let sessionId = candidates.first(where: isValidSessionId) else {
                D.error("ReadID scan succeeded without a valid session identifier (candidate count: \(candidates.count)).")
                return .failure(WDONFCScanError(
                    reason: .vendorError,
                    originalError: WDOError(message: "NFC scan succeeded without a valid session identifier.")
                ))
            }

            let country = extractCountry(session: readIDSession, vizResult: vizResult)
            D.debug("ReadID scan succeeded (hasCountry=\(country != nil)).")
            return .success(NFCScanAdapterSuccess(sessionId: sessionId, country: country))

        case .failure(let failure, _):
            D.error("ReadID result: .failure(reason=\(failure.failureReason))")
            return mapFailureReason(failure.failureReason)
        @unknown default:
            D.error("ReadID result: unknown case")
            return .failure(WDONFCScanError(
                reason: .vendorError,
                originalError: WDOError(message: "Unknown NFC scan result.")
            ))
        }
    }

    internal static func mapReadIDError(_ error: ReadIDError) -> WDONFCScanError {
        switch error {
        case .invalidConfiguration:
            return WDONFCScanError(reason: .invalidConfiguration)
        case .nfcNotSupported:
            return WDONFCScanError(reason: .nfcNotSupported)
        @unknown default:
            return WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "Unknown NFC SDK error."))
        }
    }

    internal static func mapFailureReason(_ reason: FailureReason) -> NFCScanAdapterResult {
        switch reason {
        case .userCancelled, .backNavigation:
            return .userCancelled
        case .cameraPermissionDenied:
            return .failure(WDONFCScanError(reason: .cameraPermissionDenied))
        case .noChip:
            return .failure(WDONFCScanError(reason: .noChip))
        case .wrongDocumentType:
            return .failure(WDONFCScanError(reason: .wrongDocumentType))
        case .unsupportedDocument:
            return .failure(WDONFCScanError(reason: .unsupportedDocument))
        case .nfcAccessControlError:
            return .failure(WDONFCScanError(reason: .nfcAccessControlError))
        case .sessionExpired:
            return .failure(WDONFCScanError(reason: .sessionExpired))
        case .tooManyRequestsError:
            return .failure(WDONFCScanError(reason: .tooManyRequests))
        case .backgroundTimeout:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "NFC scan timed out in background.")))
        case .vizCaptureTimeout:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "Visual document capture timed out.")))
        case .authorisationError:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "NFC scanning authorization failed.")))
        case .serverSessionError:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "NFC server session error.")))
        case .sslError:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "TLS/SSL error during NFC scanning.")))
        case .connectionError:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "Network connection error during NFC scanning.")))
        case .nfcError:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "NFC chip communication failed.")))
        case .expiredSDK:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "NFC scanning SDK license expired.")))
        @unknown default:
            return .failure(WDONFCScanError(reason: .vendorError, originalError: WDOError(message: "Unknown NFC scanning failure.")))
        }
    }

    internal static func isValidSessionId(_ sessionId: String) -> Bool {
        guard !sessionId.isEmpty, sessionId.count <= 128 else { return false }
        return sessionId.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z") ||
            (scalar >= "a" && scalar <= "z") ||
            (scalar >= "0" && scalar <= "9") ||
            scalar == "-"
        }
    }

    internal static func isValidCountryCode(_ code: String) -> Bool {
        guard code.count == 3 else { return false }
        return code.unicodeScalars.allSatisfy { $0 >= "A" && $0 <= "Z" }
    }

    private static func extractCountry(session: ReadIDSession?, vizResult: (any VIZResult)?) -> String? {
        let candidates = [
            session?.documentContent?.interpretedIssuingCountry,
            session?.documentContent?.issuingCountry,
            vizResult?.documentInfo?.issuingCountry
        ]
        for candidate in candidates {
            if let code = candidate?.uppercased(), isValidCountryCode(code) {
                return code
            }
        }
        return nil
    }

    // MARK: - Enum Mappers

    internal static func mapScreenOrientation(_ value: WDONFCScanConfiguration.ScreenOrientation) -> ScreenOrientation {
        switch value {
        case .allowAll: return .allowAll
        case .portraitOnly: return .portraitOnly
        case .landscapeOnly: return .landscapeOnly
        case .inherit: return .inherit
        }
    }

    internal static func mapDateFormat(_ value: WDONFCScanConfiguration.DateFormat) -> DateFormat {
        switch value {
        case .ddmmyy: return .DDMMYY
        case .mmddyy: return .MMDDYY
        case .yymmdd: return .YYMMDD
        }
    }

    internal static func mapDateSeparator(_ value: WDONFCScanConfiguration.DateSeparator) -> DateSeparator {
        switch value {
        case .hyphens: return .hyphens
        case .strokes: return .strokes
        case .dots: return .dots
        case .spaces: return .spaces
        }
    }

    internal static func mapAccessControlOption(_ value: WDONFCScanConfiguration.AccessControlOption) -> AccessControlOption {
        switch value {
        case .auto: return .auto
        case .bacPreferred: return .bacPreferred
        case .pacePreferred: return .pacePreferred
        case .bacOnly: return .bacOnly
        case .paceOnly: return .paceOnly
        }
    }

    internal static func mapExtendedLengthAPDU(_ value: WDONFCScanConfiguration.ExtendedLengthAPDUPreference) -> ExtendedLengthAPDUPreference {
        switch value {
        case .auto: return .auto
        case .disabled: return .disabled
        }
    }

    internal static func mapManualInputMode(_ value: WDONFCScanConfiguration.ManualInputMode) -> ManualInputMode {
        switch value {
        case .none: return .none
        case .mrzOnly: return .mrzOnly
        case .canOnly: return .canOnly
        case .all: return .all
        }
    }

    internal static func mapDocumentType(_ value: WDONFCScanConfiguration.DocumentType) -> DocumentType {
        switch value {
        case .passport: return .passport
        case .identityCardTD1: return .identityCardTD1
        case .identityCardTD2: return .identityCardTD2
        case .identityCard: return .identityCard
        case .cnis: return .cnis
        case .drivingLicence: return .drivingLicence
        case .euDrivingLicence: return .euDrivingLicence
        }
    }

    internal static func mapDataGroup(_ value: WDONFCScanConfiguration.DataGroup) -> DataGroup {
        switch value {
        case .icaoDG1: return .ICAO_DG1
        case .icaoDG2: return .ICAO_DG2
        case .icaoDG3: return .ICAO_DG3
        case .icaoDG4: return .ICAO_DG4
        case .icaoDG5: return .ICAO_DG5
        case .icaoDG6: return .ICAO_DG6
        case .icaoDG7: return .ICAO_DG7
        case .icaoDG8: return .ICAO_DG8
        case .icaoDG9: return .ICAO_DG9
        case .icaoDG10: return .ICAO_DG10
        case .icaoDG11: return .ICAO_DG11
        case .icaoDG12: return .ICAO_DG12
        case .icaoDG13: return .ICAO_DG13
        case .icaoDG14: return .ICAO_DG14
        case .icaoDG15: return .ICAO_DG15
        case .icaoDG16: return .ICAO_DG16
        case .edlDG1: return .EDL_DG1
        case .edlDG2: return .EDL_DG2
        case .edlDG3: return .EDL_DG3
        case .edlDG4: return .EDL_DG4
        case .edlDG5: return .EDL_DG5
        case .edlDG6: return .EDL_DG6
        case .edlDG7: return .EDL_DG7
        case .edlDG8: return .EDL_DG8
        case .edlDG9: return .EDL_DG9
        case .edlDG10: return .EDL_DG10
        case .edlDG11: return .EDL_DG11
        case .edlDG12: return .EDL_DG12
        case .edlDG13: return .EDL_DG13
        case .edlDG14: return .EDL_DG14
        }
    }

    internal static func mapNFCResultDataMode(_ value: WDONFCScanConfiguration.NFCResultDataMode) -> NFCResultDataMode {
        switch value {
        case .none: return .none
        case .simple: return .simple
        case .all: return .all
        }
    }

    internal static func mapVIZResultDataMode(_ value: WDONFCScanConfiguration.VIZResultDataMode) -> VIZResultDataMode {
        switch value {
        case .none: return .none
        case .accessControl: return .accessControl
        case .advancePassengerInformation: return .advancePassengerInformation
        case .all: return .all
        }
    }

    internal static func mapColorKey(_ key: WDONFCScanConfiguration.UIResources.ColorKey) -> ReadIDColor {
        switch key {
        case .textColor: return .textColor
        case .backgroundColor: return .backgroundColor
        case .primaryButtonColor: return .primaryButtonColor
        case .primaryButtonPressedColor: return .primaryButtonPressedColor
        case .primaryButtonDisabledColor: return .primaryButtonDisabledColor
        case .primaryButtonTextColor: return .primaryButtonTextColor
        case .primaryButtonPressedTextColor: return .primaryButtonPressedTextColor
        case .primaryButtonDisabledTextColor: return .primaryButtonDisabledTextColor
        case .primaryButtonBorderColor: return .primaryButtonBorderColor
        case .primaryButtonPressedBorderColor: return .primaryButtonPressedBorderColor
        case .primaryButtonDisabledBorderColor: return .primaryButtonDisabledBorderColor
        case .vizWireFrameColor: return .vizWireFrameColor
        case .sectionHeaderTextColor: return .sectionHeaderTextColor
        case .iconButtonColor: return .iconButtonColor
        case .iconButtonPressedColor: return .iconButtonPressedColor
        case .iconButtonDisabledColor: return .iconButtonDisabledColor
        case .tabTextColor: return .tabTextColor
        case .tabSelectedTextColor: return .tabSelectedTextColor
        case .tabSelectedColor: return .tabSelectedColor
        case .tabBackgroundColor: return .tabBackgroundColor
        case .errorColor: return .errorColor
        case .warningColor: return .warningColor
        case .successColor: return .successColor
        case .secondaryButtonColor: return .secondaryButtonColor
        case .secondaryButtonPressedColor: return .secondaryButtonPressedColor
        case .secondaryButtonDisabledColor: return .secondaryButtonDisabledColor
        case .secondaryButtonTextColor: return .secondaryButtonTextColor
        case .secondaryButtonPressedTextColor: return .secondaryButtonPressedTextColor
        case .secondaryButtonDisabledTextColor: return .secondaryButtonDisabledTextColor
        case .secondaryButtonBorderColor: return .secondaryButtonBorderColor
        case .secondaryButtonPressedBorderColor: return .secondaryButtonPressedBorderColor
        case .secondaryButtonDisabledBorderColor: return .secondaryButtonDisabledBorderColor
        case .statusTextColor: return .statusTextColor
        case .statusBackgroundColor: return .statusBackgroundColor
        case .carouselIndicatorSelectedColor: return .carouselIndicatorSelectedColor
        case .carouselIndicatorColor: return .carouselIndicatorColor
        case .rowSeparatorColor: return .rowSeparatorColor
        case .rowBackgroundColor: return .rowBackgroundColor
        case .rowLabelTextColor: return .rowLabelTextColor
        case .loadingColor: return .loadingColor
        case .passportColor: return .passportColor
        case .passportSymbolColor: return .passportSymbolColor
        case .passportInnerPageColor: return .passportInnerPageColor
        case .passportInnerPageContentColor: return .passportInnerPageContentColor
        case .passportThicknessColor: return .passportThicknessColor
        case .passportInnerPageThicknessColor: return .passportInnerPageThicknessColor
        case .titleTextColor: return .titleTextColor
        case .nfcTouchPointColor: return .nfcTouchPointColor
        case .placeholderTextColor: return .placeholderTextColor
        case .inputFieldBorderColor: return .inputFieldBorderColor
        case .microcopyTextColor: return .microcopyTextColor
        case .vizScanNavigationBarColor: return .vizScanNavigationBarColor
        case .vizDarkOverlayColor: return .vizDarkOverlayColor
        case .vizCaptureBackButtonColor: return .vizCaptureBackButtonColor
        case .animationBackgroundColor: return .animationBackgroundColor
        case .replayButtonBackgroundColor: return .replayButtonBackgroundColor
        case .replayButtonContentColor: return .replayButtonContentColor
        case .idColor: return .idColor
        case .drivingLicenseColor: return .drivingLicenseColor
        case .cnisIdColor: return .cnisIdColor
        case .cnisIdThicknessColor: return .cnisIdThicknessColor
        case .idContentColor: return .idContentColor
        case .drivingLicenseContentColor: return .drivingLicenseContentColor
        case .idThicknessColor: return .idThicknessColor
        case .drivingLicenseThicknessColor: return .drivingLicenseThicknessColor
        case .vizSuccessColor: return .vizSuccessColor
        case .phoneThicknessColor: return .phoneThicknessColor
        case .phoneColor: return .phoneColor
        }
    }

    internal static func mapImageKey(_ key: WDONFCScanConfiguration.UIResources.ImageKey) -> ReadIDImage {
        switch key {
        case .headerImage: return .headerImage
        case .torchButtonOn: return .torchButtonOn
        case .torchButtonOnPressed: return .torchButtonOnPressed
        case .torchButtonOff: return .torchButtonOff
        case .torchButtonOffPressed: return .torchButtonOffPressed
        case .manualInputButton: return .manualInputButton
        case .manualInputButtonPressed: return .manualInputButtonPressed
        case .replayButton: return .replayButton
        case .documentFaceImage: return .documentFaceImage
        case .nfcIcon: return .nfcIcon
        case .euFlagImage: return .euFlagImage
        case .qrCodeImage: return .qrCodeImage
        case .barcodeImage: return .barcodeImage
        case .globeSymbolImage: return .globeSymbolImage
        case .nfcSymbolImage: return .nfcSymbolImage
        case .helpIcon: return .helpIcon
        case .tableImage: return .tableImage
        case .cameraIcon: return .readidCameraIcon
        }
    }
}
#endif
