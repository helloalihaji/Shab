import AppKit
import Foundation

@MainActor
final class BrightnessController {
    enum SubZeroMethod: String {
        case overlay
        case gamma
    }

    static let shared = BrightnessController()

    /// Unified level in [-1.0, +1.0]:
    ///  •  0.0 ... +1.0  → Normal hardware backlight [0.01 ... 1.00], 0% software dim
    ///  • -1.0 ...  0.0  → Sub-Zero zone: hardware locked at 0.01, software dims up to maxSubZeroDim
    private(set) var level: Double = 0.5

    /// Maximum sub-zero darkening opacity (0.90 = 10% of minimum hardware brightness, never black).
    var maxSubZeroDim: Double {
        didSet {
            let clamped = max(0.50, min(0.94, maxSubZeroDim))
            if maxSubZeroDim != clamped { maxSubZeroDim = clamped; return }
            UserDefaults.standard.set(clamped, forKey: Keys.maxSubZeroDim)
            applyCurrentLevel(showHUD: false)
        }
    }

    var method: SubZeroMethod {
        didSet {
            UserDefaults.standard.set(method.rawValue, forKey: Keys.method)
            DisplayHardware.restoreGamma()
            SubDimOverlayManager.shared.setDimOpacity(0)
            applyCurrentLevel(showHUD: false)
        }
    }

    var onChange: ((Double) -> Void)?

    private enum Keys {
        static let savedLevel = "subdim.level"
        static let maxSubZeroDim = "subdim.maxSubZeroDim"
        static let method = "subdim.method"
    }

    private static let normalStep = 1.0 / 16.0
    private static let fineStep = 1.0 / 64.0

    private init() {
        let defaults = UserDefaults.standard
        let storedMax = defaults.double(forKey: Keys.maxSubZeroDim)
        self.maxSubZeroDim = storedMax > 0 ? max(0.50, min(0.94, storedMax)) : 0.90

        if let rawMethod = defaults.string(forKey: Keys.method),
           let parsed = SubZeroMethod(rawValue: rawMethod) {
            self.method = parsed
        } else {
            self.method = .overlay
        }

        // Sync initial state cleanly from current hardware brightness
        if let hw = DisplayHardware.readHardwareBrightness() {
            let normalizedHW = Self.hardwareToLevel(hw)
            if let saved = defaults.object(forKey: Keys.savedLevel) as? Double,
               saved < 0, hw <= DisplayHardware.safeHardwareFloor + 0.015 {
                self.level = max(-1.0, min(1.0, saved))
            } else {
                self.level = normalizedHW
            }
        } else if let saved = defaults.object(forKey: Keys.savedLevel) as? Double {
            self.level = max(-1.0, min(1.0, saved))
        }

        observeSystemEvents()
    }

    var isSubZero: Bool {
        level < -0.0005
    }

    func start() {
        syncFromHardware()
        // Ensure hardware isn't sitting at 0.0 (off)
        if let hw = DisplayHardware.readHardwareBrightness(), hw < DisplayHardware.safeHardwareFloor {
            DisplayHardware.writeHardwareBrightness(DisplayHardware.safeHardwareFloor)
        }
        if level < 0 {
            applyCurrentLevel(showHUD: false)
        } else {
            SubDimOverlayManager.shared.setDimOpacity(0)
            onChange?(level)
        }
    }

    func stepUp(fine: Bool) {
        syncFromHardware()
        let delta = fine ? Self.fineStep : Self.normalStep
        var next = level + delta
        // Snap cleanly to 0.0 boundary when crossing between Sub-Zero and Normal
        if level < -0.001 && next > -0.004 && next < delta * 0.85 {
            next = 0.0
        }
        setLevel(next, showHUD: true)
    }

    func stepDown(fine: Bool) {
        syncFromHardware()
        let delta = fine ? Self.fineStep : Self.normalStep
        var next = level - delta
        // Pause cleanly at 0.0 (hardware safe floor) before entering Sub-Zero
        if level > 0.001 && next < 0.004 && next > -delta * 0.85 {
            next = 0.0
        }
        setLevel(next, showHUD: true)
    }

    func setLevel(_ newValue: Double, showHUD: Bool) {
        level = max(-1.0, min(1.0, newValue))
        UserDefaults.standard.set(level, forKey: Keys.savedLevel)
        applyCurrentLevel(showHUD: showHUD)
    }

    func shutdown() {
        SubDimOverlayManager.shared.tearDown()
        DisplayHardware.restoreGamma()
    }

    func syncFromHardware() {
        guard let hw = DisplayHardware.readHardwareBrightness() else { return }
        let floor = DisplayHardware.safeHardwareFloor

        if level < 0 {
            // If macOS Control Center / wake / user raised hardware brightness above the floor,
            // exit Sub-Zero cleanly instead of snapping hardware back down to 1%.
            if hw > floor + 0.025 {
                level = Self.hardwareToLevel(hw)
                UserDefaults.standard.set(level, forKey: Keys.savedLevel)
                SubDimOverlayManager.shared.setDimOpacity(0)
                if method == .gamma {
                    DisplayHardware.restoreGamma()
                }
                onChange?(level)
            }
            return
        }

        let liveLevel = Self.hardwareToLevel(hw)
        if abs(liveLevel - level) > 0.02 {
            level = liveLevel
            UserDefaults.standard.set(level, forKey: Keys.savedLevel)
            onChange?(level)
        }
    }

    private func applyCurrentLevel(showHUD: Bool) {
        let floor = Double(DisplayHardware.safeHardwareFloor)

        if level >= 0 {
            let hw = Float(floor + level * (1.0 - floor))
            DisplayHardware.writeHardwareBrightness(hw)
            SubDimOverlayManager.shared.setDimOpacity(0)
            if method == .gamma {
                DisplayHardware.restoreGamma()
            }
        } else {
            DisplayHardware.writeHardwareBrightness(DisplayHardware.safeHardwareFloor)
            let subDepth = min(1.0, max(0.0, -level))
            let dimFraction = subDepth * maxSubZeroDim

            switch method {
            case .overlay:
                SubDimOverlayManager.shared.setDimOpacity(CGFloat(dimFraction))
            case .gamma:
                DisplayHardware.applyGammaScale(Float(1.0 - dimFraction))
            }
        }

        onChange?(level)
        if showHUD {
            BrightnessHUD.shared.present(level: level)
        }
    }

    private static func hardwareToLevel(_ hw: Float) -> Double {
        let floor = Double(DisplayHardware.safeHardwareFloor)
        let clamped = max(floor, min(1.0, Double(hw)))
        return (clamped - floor) / (1.0 - floor)
    }

    private func handleSystemDisplayEvent(syncOverlayScreens: Bool) {
        syncFromHardware()

        if syncOverlayScreens {
            SubDimOverlayManager.shared.syncScreens()
        }

        if level < 0 {
            applyCurrentLevel(showHUD: false)
        } else {
            if let hw = DisplayHardware.readHardwareBrightness(), hw < DisplayHardware.safeHardwareFloor {
                DisplayHardware.writeHardwareBrightness(DisplayHardware.safeHardwareFloor)
            }
            SubDimOverlayManager.shared.setDimOpacity(0)
            if method == .gamma {
                DisplayHardware.restoreGamma()
            }
            onChange?(level)
        }
    }

    private func observeSystemEvents() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemDisplayEvent(syncOverlayScreens: true)
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemDisplayEvent(syncOverlayScreens: false)
            }
        }
    }
}
