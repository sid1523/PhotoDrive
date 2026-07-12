import Foundation
import Network

final class LocalNetworkPermissionPrompter {
    private let queue = DispatchQueue(label: "PhotoDrive.LocalNetworkPermission")
    private var browser: NWBrowser?

    func triggerPromptIfNeeded() {
        browser?.cancel()

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false

        let browser = NWBrowser(
            for: .bonjour(type: "_photosink._tcp", domain: nil),
            using: parameters
        )

        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready, .failed, .cancelled:
                self?.browser?.cancel()
                self?.browser = nil
            default:
                break
            }
        }

        browser.browseResultsChangedHandler = { _, _ in }
        self.browser = browser
        browser.start(queue: queue)

        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.browser?.cancel()
            self?.browser = nil
        }
    }
}
