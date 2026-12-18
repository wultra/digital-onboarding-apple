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
import UIKit

/// Configuration for the integrated NFC document scanning flow.
public struct WDONFCScanConfiguration {

    /// Fallback HTTPS base URL of the NFC scanning server, used only if the backend does not provide one.
    public var baseUrl: URL?

    /// How the NFC scanning UI is presented from the given presenter view controller.
    public var presentationStyle: PresentationStyle

    /// Behavioral and capture options for the NFC scanning flow.
    public var options: Options

    /// Visual styling, typography, layout metrics, colors, images, and localization overrides.
    public var uiResources: UIResources

    /// Creates a new NFC scan configuration.
    ///
    /// - Parameters:
    ///   - baseUrl: Optional fallback HTTPS server base URL.
    ///   - presentationStyle: Presentation style for the scanning UI (defaults to `.modal(.fullScreen)`).
    ///   - options: Behavioral and capture options.
    ///   - uiResources: Visual styling and localization overrides.
    public init(
        baseUrl: URL? = nil,
        presentationStyle: PresentationStyle = .modal(.fullScreen),
        options: Options = .init(),
        uiResources: UIResources = .init()
    ) {
        self.baseUrl = baseUrl
        self.presentationStyle = presentationStyle
        self.options = options
        self.uiResources = uiResources
    }

    /// Presentation mode for the NFC scanning flow UI.
    public enum PresentationStyle {
        /// Presents the scanning flow modally on the presenter view controller.
        case modal(UIModalPresentationStyle = .fullScreen)
        /// Pushes the scanning flow onto the presenter's navigation controller (or the presenter itself if it is a `UINavigationController`).
        case push(lastViewController: UIViewController? = nil)
    }
}

// MARK: - Options

public extension WDONFCScanConfiguration {

    /// Behavioral and capture options for the integrated NFC document scanning flow.
    ///
    /// Optional properties leave the underlying scanning SDK's built-in defaults intact when `nil`.
    struct Options {

        // MARK: Common

        /// ISO language code override for the scanning UI (e.g. `"en"`, `"cs"`, `"de"`).
        public var language: String?
        /// Supported screen orientation mode during the scanning flow.
        public var screenOrientation: ScreenOrientation?
        /// Maximum time in seconds the app may remain in the background before cancelling the flow.
        public var backgroundTimeout: TimeInterval?
        /// Date format used on manual input and result screens.
        public var dateFormat: DateFormat?
        /// Separator character used in formatted dates.
        public var dateSeparator: DateSeparator?
        /// Whether personal data displayed in the UI should be masked.
        public var shouldMaskPersonalData: Bool?
        /// Whether instruction animations are shown only on first use.
        public var shouldOnlyShowInstructionsOnFirstUse: Bool?
        /// Whether a confirmation alert is shown when the user attempts to dismiss the flow.
        public var shouldAskDismissConfirmation: Bool?
        /// Number of times instruction animations play (`0` disables animations, negative loops indefinitely).
        public var instructionsPlayCount: Int?
        /// Whether TLS certificate pinning is enforced (disable only for local debugging).
        public var shouldUsePinning: Bool?
        /// Custom base64-encoded SHA-256 SPKI hashes for TLS pinning.
        public var tlsPins: [String]?
        /// Custom pins for application-level encryption.
        public var applicationLevelEncryptionPins: [String]?
        /// Whether the underlying scanning SDK logs diagnostic messages to the console.
        public var shouldLogToConsole: Bool?

        // MARK: NFC

        /// Whether to display the NFC result summary screen after reading completes. Defaults to `false`.
        public var shouldShowNFCResult: Bool = false
        /// Fine-grained visibility configuration for the NFC result screen.
        public var nfcResultScreenConfiguration: NFCResultScreenConfiguration?
        /// Whether face and signature images are read from the NFC chip.
        public var shouldReadImages: Bool?
        /// Number of failed NFC attempts after which the user is offered to skip NFC reading.
        public var allowSkipReadingAfterAttempts: Int?
        /// Preferred chip access control protocol strategy (BAC / PACE).
        public var accessControlOption: AccessControlOption?
        /// Extended-length APDU preference for NFC chip communication.
        public var extendedLengthAPDUPreference: ExtendedLengthAPDUPreference?
        /// Whether interrupted NFC reading may be resumed from the last read data group.
        public var allowResumeNFCReading: Bool?
        /// Explicit subset of chip data groups allowed to be read.
        public var allowedDataGroupsToRead: [DataGroup]?
        /// Whether to show the NFC instruction carousel before reading.
        public var shouldShowInstructionCarousel: Bool?

        // MARK: Visual Inspection Zone (VIZ)

        /// Allowed document types for visual capture. When `nil`, automatically derived from the active `nextDocumentToScan.type`.
        public var allowedDocumentTypes: [DocumentType]?
        /// Whether to show the document type selection screen inside the scanning UI.
        public var shouldShowDocumentSelection: Bool?
        /// Whether to show the camera torch toggle button during visual capture.
        public var shouldShowTorchButton: Bool?
        /// Whether to play a shutter sound when a visual capture completes.
        public var shouldPlayShutterSound: Bool?
        /// Timeout in seconds for visual document capture.
        public var vizCaptureTimeout: TimeInterval?
        /// Whether personal number extraction is required during visual capture.
        public var shouldRequirePersonalNumber: Bool?
        /// Whether to display the VIZ confirmation screen after capture.
        public var shouldShowVIZConfirmation: Bool?
        /// Fine-grained configuration for the VIZ confirmation screen.
        public var vizConfirmationScreenConfiguration: VIZConfirmationScreenConfiguration?
        /// Whether to display the VIZ result screen after capture.
        public var shouldShowVIZResult: Bool?
        /// Fine-grained configuration for the VIZ result screen.
        public var vizResultScreenConfiguration: VIZResultScreenConfiguration?

        // MARK: Access Control

        /// Manual input fallback mode for MRZ / CAN entry.
        public var manualInputMode: ManualInputMode?
        /// Whether the session may be committed without completing NFC reading.
        public var shouldCommitSessionWithoutNFC: Bool?

        public init() {}
    }

    /// Supported screen orientations during NFC scanning.
    enum ScreenOrientation: String, CaseIterable, Sendable {
        case allowAll
        case portraitOnly
        case landscapeOnly
        case inherit
    }

    /// Date ordering format for display and manual input.
    enum DateFormat: String, CaseIterable, Sendable {
        case ddmmyy
        case mmddyy
        case yymmdd
    }

    /// Separator used when displaying dates.
    enum DateSeparator: String, CaseIterable, Sendable {
        case hyphens
        case strokes
        case dots
        case spaces
    }

    /// Preferred NFC chip access control protocol strategy.
    enum AccessControlOption: String, CaseIterable, Sendable {
        case auto
        case bacPreferred
        case pacePreferred
        case bacOnly
        case paceOnly
    }

    /// Extended-length APDU preference for NFC communication.
    enum ExtendedLengthAPDUPreference: String, CaseIterable, Sendable {
        case auto
        case disabled
    }

    /// Manual input fallback options when optical capture cannot read MRZ/CAN.
    enum ManualInputMode: String, CaseIterable, Sendable {
        case none
        case mrzOnly
        case canOnly
        case all
    }

    /// Document types supported by the visual capture step.
    enum DocumentType: String, CaseIterable, Sendable {
        case passport
        case identityCardTD1
        case identityCardTD2
        case identityCard
        case cnis
        case drivingLicence
        case euDrivingLicence
    }

    /// Chip data groups that can be read from ICAO 9303 and EU eDL documents.
    enum DataGroup: String, CaseIterable, Sendable {
        case icaoDG1
        case icaoDG2
        case icaoDG3
        case icaoDG4
        case icaoDG5
        case icaoDG6
        case icaoDG7
        case icaoDG8
        case icaoDG9
        case icaoDG10
        case icaoDG11
        case icaoDG12
        case icaoDG13
        case icaoDG14
        case icaoDG15
        case icaoDG16
        case edlDG1
        case edlDG2
        case edlDG3
        case edlDG4
        case edlDG5
        case edlDG6
        case edlDG7
        case edlDG8
        case edlDG9
        case edlDG10
        case edlDG11
        case edlDG12
        case edlDG13
        case edlDG14
    }

    /// Data detail level displayed on the NFC result screen.
    enum NFCResultDataMode: String, CaseIterable, Sendable {
        case none
        case simple
        case all
    }

    /// Data detail level displayed on the VIZ result screen.
    enum VIZResultDataMode: String, CaseIterable, Sendable {
        case none
        case accessControl
        case advancePassengerInformation
        case all
    }

    /// Display configuration for the NFC result screen.
    struct NFCResultScreenConfiguration: Equatable, Sendable {
        public var shouldShowFaceImage: Bool?
        public var shouldShowSignatureImage: Bool?
        public var nfcResultDataMode: NFCResultDataMode?
        public var shouldShowVerificationResult: Bool?
        public var shouldShowSecurityResult: Bool?

        public init(
            shouldShowFaceImage: Bool? = nil,
            shouldShowSignatureImage: Bool? = nil,
            nfcResultDataMode: NFCResultDataMode? = nil,
            shouldShowVerificationResult: Bool? = nil,
            shouldShowSecurityResult: Bool? = nil
        ) {
            self.shouldShowFaceImage = shouldShowFaceImage
            self.shouldShowSignatureImage = shouldShowSignatureImage
            self.nfcResultDataMode = nfcResultDataMode
            self.shouldShowVerificationResult = shouldShowVerificationResult
            self.shouldShowSecurityResult = shouldShowSecurityResult
        }
    }

    /// Display configuration for the VIZ confirmation screen.
    struct VIZConfirmationScreenConfiguration: Equatable, Sendable {
        public var shouldShowFaceImage: Bool?
        public var shouldShowQRCodeImage: Bool?

        public init(
            shouldShowFaceImage: Bool? = nil,
            shouldShowQRCodeImage: Bool? = nil
        ) {
            self.shouldShowFaceImage = shouldShowFaceImage
            self.shouldShowQRCodeImage = shouldShowQRCodeImage
        }
    }

    /// Display configuration for the VIZ result screen.
    struct VIZResultScreenConfiguration: Equatable, Sendable {
        public var shouldShowVIZImage: Bool?
        public var shouldShowFaceImage: Bool?
        public var shouldShowQRCodeImage: Bool?
        public var shouldShowQRCodeValue: Bool?
        public var shouldShowMRZImage: Bool?
        public var shouldShowMRZText: Bool?
        public var shouldShowMRZFieldImages: Bool?
        public var vizResultDataMode: VIZResultDataMode?
        public var shouldShowVIZPerformanceResult: Bool?

        public init() {}
    }
}

// MARK: - UIResources

public extension WDONFCScanConfiguration {

    /// Visual styling, typography, layout metrics, colors, images, and localization overrides for the NFC scanning UI.
    struct UIResources {

        /// Custom bundle providing localized strings, color assets, and image assets.
        public var customBundle: Bundle?
        /// Custom `.strings` table name inside `customBundle`.
        public var customStringTableName: String?

        /// Dynamic color overrides keyed by semantic UI color role.
        public var colors: [ColorKey: UIColor] = [:]
        /// Dynamic image overrides keyed by semantic UI image role.
        public var images: [ImageKey: UIImage] = [:]

        // MARK: Typography

        /// Whether Dynamic Type scaling is enabled.
        public var isDynamicTypeEnabled: Bool?
        /// Base body text size.
        public var textSize: CGFloat?
        /// Section header text size.
        public var sectionHeaderTextSize: CGFloat?
        /// Section header font.
        public var sectionHeaderFont: UIFont?
        /// Row label text size.
        public var rowLabelTextSize: CGFloat?
        /// Row label font.
        public var rowLabelFont: UIFont?
        /// Body text font.
        public var textFont: UIFont?
        /// Button label font.
        public var buttonFont: UIFont?
        /// Text field font.
        public var textFieldFont: UIFont?
        /// Screen title font.
        public var titleFont: UIFont?

        // MARK: Buttons & Controls

        /// Standard button height.
        public var buttonHeight: CGFloat?
        /// Optional fixed button width.
        public var buttonWidth: CGFloat?
        /// Button corner radius.
        public var buttonCornerRadius: CGFloat?
        /// Button text size.
        public var buttonTextSize: CGFloat?
        /// Button text weight.
        public var buttonTextWeight: UIFont.Weight?
        /// Button border stroke width.
        public var buttonStrokeWidth: CGFloat?
        /// Button content edge insets.
        public var buttonContentInsets: UIEdgeInsets?
        /// Button icon size.
        public var buttonIconSize: CGFloat?
        /// Optional transformer applied to `UIButton.Configuration` instances in the scanning UI.
        public var buttonConfigurationTransformer: ((UIButton.Configuration) -> UIButton.Configuration)?
        /// Stroke width of the visual capture wireframe overlay.
        public var wireframeStrokeWidth: CGFloat?

        // MARK: Layout & Spacing

        /// Standard horizontal screen margin.
        public var margin: CGFloat?
        /// Top margin in portrait orientation.
        public var marginTop: CGFloat?
        /// Top margin in landscape orientation.
        public var marginTopLandscape: CGFloat?
        /// Bottom margin in portrait orientation.
        public var marginBottom: CGFloat?
        /// Bottom margin in landscape orientation.
        public var marginBottomLandscape: CGFloat?
        /// Spacing between title and body text in portrait orientation.
        public var titleBodySpacing: CGFloat?
        /// Spacing between title and body text in landscape orientation.
        public var titleBodySpacingLandscape: CGFloat?
        /// General vertical spacing in portrait orientation.
        public var spacing: CGFloat?
        /// General vertical spacing in landscape orientation.
        public var spacingLandscape: CGFloat?
        /// Spacing between buttons in portrait orientation.
        public var buttonSpacing: CGFloat?
        /// Spacing between buttons in landscape orientation.
        public var buttonSpacingLandscape: CGFloat?
        /// Spacing between main content and buttons in portrait orientation.
        public var contentButtonSpacing: CGFloat?
        /// Spacing between main content and buttons in landscape orientation.
        public var contentButtonSpacingLandscape: CGFloat?

        /// Configuration for the instruction animation replay button.
        public var animationReplayButtonConfig: ReplayButtonConfiguration?

        public init() {}

        /// Layout configuration for the instruction animation replay button.
        public struct ReplayButtonConfiguration: Equatable, Sendable {
            public var paddingVertical: CGFloat
            public var paddingHorizontal: CGFloat
            public var cornerRadius: CGFloat

            public init(
                paddingVertical: CGFloat = 8,
                paddingHorizontal: CGFloat = 16,
                cornerRadius: CGFloat = 24
            ) {
                self.paddingVertical = paddingVertical
                self.paddingHorizontal = paddingHorizontal
                self.cornerRadius = cornerRadius
            }
        }

        /// Semantic color keys supported by the NFC scanning UI.
        public enum ColorKey: Hashable, CaseIterable, Sendable {
            case textColor
            case backgroundColor
            case primaryButtonColor
            case primaryButtonPressedColor
            case primaryButtonDisabledColor
            case primaryButtonTextColor
            case primaryButtonPressedTextColor
            case primaryButtonDisabledTextColor
            case primaryButtonBorderColor
            case primaryButtonPressedBorderColor
            case primaryButtonDisabledBorderColor
            case vizWireFrameColor
            case sectionHeaderTextColor
            case iconButtonColor
            case iconButtonPressedColor
            case iconButtonDisabledColor
            case tabTextColor
            case tabSelectedTextColor
            case tabSelectedColor
            case tabBackgroundColor
            case errorColor
            case warningColor
            case successColor
            case secondaryButtonColor
            case secondaryButtonPressedColor
            case secondaryButtonDisabledColor
            case secondaryButtonTextColor
            case secondaryButtonPressedTextColor
            case secondaryButtonDisabledTextColor
            case secondaryButtonBorderColor
            case secondaryButtonPressedBorderColor
            case secondaryButtonDisabledBorderColor
            case statusTextColor
            case statusBackgroundColor
            case carouselIndicatorSelectedColor
            case carouselIndicatorColor
            case rowSeparatorColor
            case rowBackgroundColor
            case rowLabelTextColor
            case loadingColor
            case passportColor
            case passportSymbolColor
            case passportInnerPageColor
            case passportInnerPageContentColor
            case passportThicknessColor
            case passportInnerPageThicknessColor
            case titleTextColor
            case nfcTouchPointColor
            case placeholderTextColor
            case inputFieldBorderColor
            case microcopyTextColor
            case vizScanNavigationBarColor
            case vizDarkOverlayColor
            case vizCaptureBackButtonColor
            case animationBackgroundColor
            case replayButtonBackgroundColor
            case replayButtonContentColor
            case idColor
            case drivingLicenseColor
            case cnisIdColor
            case cnisIdThicknessColor
            case idContentColor
            case drivingLicenseContentColor
            case idThicknessColor
            case drivingLicenseThicknessColor
            case vizSuccessColor
            case phoneThicknessColor
            case phoneColor
        }

        /// Semantic image keys supported by the NFC scanning UI.
        public enum ImageKey: Hashable, CaseIterable, Sendable {
            case headerImage
            case torchButtonOn
            case torchButtonOnPressed
            case torchButtonOff
            case torchButtonOffPressed
            case manualInputButton
            case manualInputButtonPressed
            case replayButton
            case documentFaceImage
            case nfcIcon
            case euFlagImage
            case qrCodeImage
            case barcodeImage
            case globeSymbolImage
            case nfcSymbolImage
            case helpIcon
            case tableImage
            case cameraIcon
        }
    }
}
#endif
