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
import ObjectiveC
internal import iProov

/// Presence check provider backed by iProov.
@MainActor
struct IProovPresenceCheckProvider: PresenceCheckProvider {

    func launch(
        streamingURL: URL,
        token: String,
        options: WDOPresenceCheckConfiguration.Options,
        presenter: UIViewController,
        onEvent: @escaping @MainActor (PresenceCheckEvent) -> Void
    ) -> PresenceCheckSession {

        let delegate = IProovPresenterDelegate(presenter: presenter)
        let iProovOptions = options.makeIProovOptions()
        iProovOptions.presentationDelegate = delegate

        let session = iProov.IProov.launch(streamingURL: streamingURL, token: token, options: iProovOptions) { status in
            // iProov calls back on the main thread
            MainActor.assumeIsolated {
                switch status {
                case .connecting:
                    onEvent(.connecting)
                case .connected:
                    onEvent(.connected)
                case .processing(let progress, let message):
                    onEvent(.processing(progress: progress, message: message))
                case .success:
                    onEvent(.success)
                case .failure(let reasons):
                    onEvent(.failure(feedbackCodes: reasons.map(\.feedbackCode)))
                case .canceled:
                    onEvent(.canceled)
                case .error(let error):
                    onEvent(.error(error))
                @unknown default:
                    break
                }
            }
        }
        return Session(session: session, delegate: delegate)
    }

    @MainActor
    private final class Session: PresenceCheckSession {
        let session: iProov.Session
        let delegate: IProovPresenterDelegate // Retain the weak iProov delegate before presentation.

        init(session: iProov.Session, delegate: IProovPresenterDelegate) {
            self.session = session
            self.delegate = delegate
        }

        func cancel() {
            session.cancel()
        }
    }
}

/// Presents and dismisses the iProov UI on top of the presenter provided by the app.
final class IProovPresenterDelegate: NSObject, IProovPresentationDelegate {

    private static var associationKey: UInt8 = 0
    private weak var presenter: UIViewController?

    init(presenter: UIViewController) {
        self.presenter = presenter
    }

    func present(iProovViewController: UIViewController, completion: (() -> Void)?) {
        var top = presenter
        while let presented = top?.presentedViewController {
            top = presented
        }
        guard let top else {
            D.error("Presenter was released before the presence check UI could be presented.")
            completion?()
            return
        }
        // The session can end before iProov asks its weak delegate to dismiss the UI.
        objc_setAssociatedObject(iProovViewController, &Self.associationKey, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        iProovViewController.modalPresentationStyle = .fullScreen // iProov pauses the capture when shown as a sheet
        top.present(iProovViewController, animated: true, completion: completion)
    }

    func dismiss(iProovViewController: UIViewController, completion: (() -> Void)?) {
        iProovViewController.dismiss(animated: true, completion: completion)
    }
}

private extension WDOPresenceCheckConfiguration.Options {

    func makeIProovOptions() -> iProov.Options {
        let result = iProov.Options()

        switch filter {
        case .natural(let style):
            result.filter = iProov.Options.NaturalFilter(style: style == .blur ? .blur : .clear)
        case .lineDrawing(let style, let foreground, let background):
            let mapped: iProov.Options.LineDrawingFilter.Style
            switch style {
            case .shaded: mapped = .shaded
            case .classic: mapped = .classic
            case .vibrant: mapped = .vibrant
            }
            result.filter = iProov.Options.LineDrawingFilter(style: mapped, foregroundColor: foreground, backgroundColor: background)
        }

        result.stringsBundle = stringsBundle
        result.stringsTable = stringsTable
        result.titleTextColor = titleTextColor
        result.closeButtonTintColor = closeButtonTintColor
        if let closeButtonImage {
            result.closeButtonImage = closeButtonImage
        }
        result.title = title
        result.font = font
        result.logoImage = logoImage
        result.promptTextColor = promptTextColor
        result.promptBackgroundColor = promptBackgroundColor
        result.promptRoundedCorners = promptRoundedCorners
        result.disableExteriorEffects = disableExteriorEffects
        result.surroundColor = surroundColor
        result.headerBackgroundColor = headerBackgroundColor
        result.certificates = certificates
        result.timeout = timeout

        let gpa = result.genuinePresenceAssurance
        gpa.notReadyOvalStrokeColor = genuinePresenceAssurance.notReadyOvalStrokeColor
        gpa.readyOvalStrokeColor = genuinePresenceAssurance.readyOvalStrokeColor
        gpa.controlXPosition = genuinePresenceAssurance.controlXPosition
        gpa.controlYPosition = genuinePresenceAssurance.controlYPosition
        gpa.scanningPrompts = genuinePresenceAssurance.scanningPrompts
        gpa.accessibility.isColorEnabled = genuinePresenceAssurance.accessibility.isColorEnabled
        gpa.accessibility.isSoundEnabled = genuinePresenceAssurance.accessibility.isSoundEnabled
        gpa.accessibility.isVibrationEnabled = genuinePresenceAssurance.accessibility.isVibrationEnabled

        result.livenessAssurance.ovalStrokeColor = livenessAssurance.ovalStrokeColor
        result.livenessAssurance.completedOvalStrokeColor = livenessAssurance.completedOvalStrokeColor

        return result
    }
}

#endif
