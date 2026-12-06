import Foundation
import Sparkle

/// Wraps Sparkle's standard updater. Pre-release builds ship with an empty `SUPublicEDKey`; in that
/// case Sparkle is never started, so there are no failing update checks, and the menu item is
/// disabled with an explanation.
@MainActor
final class Updater {
    static let shared = Updater()

    private let controller: SPUStandardUpdaterController?

    /// True when the app carries a Sparkle public key, meaning it came from a signed release.
    let isEnabled: Bool

    private init() {
        let key = (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        isEnabled = !key.isEmpty
        controller = isEnabled
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            : nil
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}
