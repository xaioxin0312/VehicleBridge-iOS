import Foundation
import AudioToolbox
import UIKit

/// Local foreground feedback for manual/automatic BLE command results.
/// Feedback is cosmetic: it never proves a physical vehicle action and never
/// changes command admission or journal state.
@MainActor
enum BleFeedback {
    static let soundEnabledKey = "vehiclebridge.ble.feedbackSound"
    static let hapticEnabledKey = "vehiclebridge.ble.feedbackHaptic"

    static var soundEnabled: Bool {
        get { UserDefaults.standard.object(forKey: soundEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: soundEnabledKey) }
    }

    static var hapticEnabled: Bool {
        get { UserDefaults.standard.object(forKey: hapticEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: hapticEnabledKey) }
    }

    static func play(confirmed: Bool) {
        guard UIApplication.shared.applicationState == .active else { return }
        if hapticEnabled {
            let generator = UINotificationFeedbackGenerator()
            generator.prepare()
            generator.notificationOccurred(confirmed ? .success : .error)
        }
        if soundEnabled {
            // Built-in short system sound; the hardware silent switch still applies.
            AudioServicesPlaySystemSound(confirmed ? 1057 : 1007)
        }
    }
}
