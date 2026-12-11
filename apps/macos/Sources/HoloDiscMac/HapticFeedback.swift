import AppKit
import Observation

/// Subtle macOS Force Touch trackpad haptics for tactile precision moments:
/// polar guide snapping, mode/symmetry detents, control resets, and burn/AI completion.
@MainActor
@Observable
final class HapticManager {
    static let shared = HapticManager()
    private static let defaultsKey = "HoloDisc.hapticsEnabled.v1"

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.defaultsKey)
        }
    }

    private var lastSnapTime: TimeInterval = 0

    private init() {
        if UserDefaults.standard.object(forKey: Self.defaultsKey) != nil {
            isEnabled = UserDefaults.standard.bool(forKey: Self.defaultsKey)
        } else {
            isEnabled = true
        }
    }

    /// Crisp magnetic click when snapping to a polar ring/clock guide or resetting a control.
    func alignment(throttled: Bool = false) {
        guard isEnabled else { return }
        if throttled {
            let now = CACurrentMediaTime()
            guard now - lastSnapTime >= 0.055 else { return }
            lastSnapTime = now
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Subtle detent when switching studio modes, symmetry patterns, or appearance options.
    func detent() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// Gentle tactile pulse on meaningful completion (burn complete, AI turn finished).
    func confirmation() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
}
