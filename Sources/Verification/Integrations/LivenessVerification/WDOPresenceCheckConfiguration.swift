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

/// Configuration of the presence check performed by `WDOVerificationService.startPresenceCheck`.
///
/// The `Options` mirror the options of the underlying liveness library 1:1, so no vendor types are exposed.
public struct WDOPresenceCheckConfiguration {

    /// Streaming (WebSocket) URL of the liveness service.
    public var url: URL

    /// Appearance and behavior options.
    public var options: Options

    /// Creates the configuration.
    ///
    /// - Parameters:
    ///   - url: Streaming URL. Must use the `wss` scheme.
    ///   - options: Appearance and behavior options.
    public init(
        url: URL = URL(string: "wss://eu3.rp.secure.iproov.me/ws")!,
        options: Options = Options()
    ) {
        self.url = url
        self.options = options
    }

    /// Appearance and behavior options of the presence check.
    public struct Options {

        /// Filter used for the face preview.
        public var filter: Filter = .natural(.clear)
        /// Bundle from which localized strings should be retrieved.
        public var stringsBundle: Bundle?
        /// Strings table from which localized strings should be retrieved.
        public var stringsTable: String?
        /// Text color of the title.
        public var titleTextColor: UIColor = .white
        /// Tint color of the close button.
        public var closeButtonTintColor: UIColor = .white
        /// Custom close button image. When `nil`, the default image is used.
        public var closeButtonImage: UIImage?
        /// Title displayed at the top of the screen.
        public var title: String?
        /// Name of the font used for the title and prompts.
        public var font: String = "HelveticaNeue-Medium"
        /// Logo displayed next to the title.
        public var logoImage: UIImage?
        /// Color of the prompt text.
        public var promptTextColor: UIColor = .white
        /// Background color of the prompt.
        public var promptBackgroundColor: UIColor = UIColor.black.withAlphaComponent(0.8)
        /// Whether the prompt has rounded corners.
        public var promptRoundedCorners: Bool = true
        /// Whether the blur and vignette effect outside of the oval should be disabled.
        public var disableExteriorEffects: Bool = false
        /// Color applied to the area outside of the oval.
        public var surroundColor: UIColor = UIColor.black.withAlphaComponent(0.4)
        /// Color of the header bar.
        public var headerBackgroundColor: UIColor?
        /// Certificate pins (SHA-256 hashes of the certificate's Subject Public Key Info).
        public var certificates: [String] = []
        /// Network timeout of the WebSocket connection (in seconds).
        public var timeout: TimeInterval = 10
        /// Options of the Genuine Presence Assurance.
        public var genuinePresenceAssurance = GenuinePresenceAssuranceOptions()
        /// Options of the Liveness Assurance.
        public var livenessAssurance = LivenessAssuranceOptions()

        /// Creates options with default values.
        public init() {}

        /// Filter used for the face preview.
        public enum Filter {
            /// Direct visualization of the user's face.
            case natural(NaturalStyle)
            /// Line-drawing visualization of the user's face.
            case lineDrawing(
                style: LineDrawingStyle = .shaded,
                foregroundColor: UIColor = UIColor(red: 64 / 255, green: 64 / 255, blue: 64 / 255, alpha: 1),
                backgroundColor: UIColor = UIColor(red: 250 / 255, green: 250 / 255, blue: 250 / 255, alpha: 1)
            )

            /// Style of the natural filter.
            public enum NaturalStyle {
                case clear
                case blur
            }

            /// Style of the line-drawing filter.
            public enum LineDrawingStyle {
                case shaded
                case classic
                case vibrant
            }
        }
    }

    /// Genuine Presence Assurance options.
    public struct GenuinePresenceAssuranceOptions {
        /// Oval stroke color when the face is not ready.
        public var notReadyOvalStrokeColor: UIColor = .white
        /// Oval stroke color when the face is ready.
        public var readyOvalStrokeColor: UIColor = UIColor(red: 1 / 255, green: 172 / 255, blue: 65 / 255, alpha: 1)
        /// Whether to guide the user's face position on the x axis.
        public var controlXPosition: Bool = false
        /// Whether to guide the user's face position on the y axis.
        public var controlYPosition: Bool = false
        /// Whether to show the "Scanning" and "Scan Completed" prompts.
        public var scanningPrompts: Bool = false
        /// Accessibility options.
        public var accessibility = Accessibility()

        /// Creates options with default values.
        public init() {}

        /// Accessibility options for users with low vision.
        public struct Accessibility {
            /// Sweeps the surround color according to the face position.
            public var isColorEnabled: Bool = false
            /// Plays sounds guiding the face position.
            public var isSoundEnabled: Bool = false
            /// Vibrates to guide the face position.
            public var isVibrationEnabled: Bool = false

            /// Creates options with default values.
            public init() {}
        }
    }

    /// Liveness Assurance options.
    public struct LivenessAssuranceOptions {
        /// Oval stroke color during the scan.
        public var ovalStrokeColor: UIColor = .white
        /// Oval stroke color after the scan completes.
        public var completedOvalStrokeColor: UIColor = UIColor(red: 1 / 255, green: 172 / 255, blue: 65 / 255, alpha: 1)

        /// Creates options with default values.
        public init() {}
    }
}

#endif
