import AppKit
import CoreGraphics
import Darwin
import os

@MainActor
enum DisplayHardware {
    /// Hard safety floor: never send < 0.01 to DisplayServices so LED backlight never cuts off.
    static let safeHardwareFloor: Float = 0.01

    private static let logger = Logger(subsystem: "com.alirezahaji.subdim", category: "Hardware")

    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let symbols: (get: GetBrightnessFn?, set: SetBrightnessFn?) = {
        guard let handle = dlopen(
            "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
            RTLD_LAZY
        ) else {
            return (nil, nil)
        }
        let getSym = dlsym(handle, "DisplayServicesGetBrightness")
        let setSym = dlsym(handle, "DisplayServicesSetBrightness")
        let getFn = getSym.map { unsafeBitCast($0, to: GetBrightnessFn.self) }
        let setFn = setSym.map { unsafeBitCast($0, to: SetBrightnessFn.self) }
        return (getFn, setFn)
    }()

    static func targetDisplayID() -> CGDirectDisplayID {
        var online = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        if CGGetOnlineDisplayList(16, &online, &count) == .success {
            for i in 0..<Int(count) where CGDisplayIsBuiltin(online[i]) != 0 {
                return online[i]
            }
        }
        return CGMainDisplayID()
    }

    static func readHardwareBrightness() -> Float? {
        guard let getFn = symbols.get else { return nil }
        var value: Float = 0
        let status = getFn(targetDisplayID(), &value)
        guard status == 0, value.isFinite else { return nil }
        return max(0, min(1, value))
    }

    static func writeHardwareBrightness(_ requested: Float) {
        let safeValue = max(safeHardwareFloor, min(1.0, requested))
        guard let setFn = symbols.set else {
            logger.error("DisplayServicesSetBrightness unavailable")
            return
        }
        let status = setFn(targetDisplayID(), safeValue)
        if status != 0 {
            logger.error("DisplayServicesSetBrightness returned \(status)")
        }
    }

    static func applyGammaScale(_ scale: Float) {
        let clamped = max(0.08, min(1.0, scale))
        if clamped >= 0.999 {
            CGDisplayRestoreColorSyncSettings()
            return
        }
        _ = CGSetDisplayTransferByFormula(
            targetDisplayID(),
            0, clamped, 1.0,
            0, clamped, 1.0,
            0, clamped, 1.0
        )
    }

    static func restoreGamma() {
        CGDisplayRestoreColorSyncSettings()
    }
}

private final class FullScreenDimWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class SubDimOverlayManager {
    static let shared = SubDimOverlayManager()

    private var windows: [CGDirectDisplayID: NSWindow] = [:]
    private var currentAlpha: CGFloat = 0

    private init() {}

    func setDimOpacity(_ opacity: CGFloat) {
        let clamped = max(0, min(0.92, opacity))
        currentAlpha = clamped

        if clamped <= 0.001 {
            for window in windows.values {
                window.alphaValue = 0
                window.orderOut(nil)
            }
            return
        }

        syncScreens()
        for window in windows.values {
            window.alphaValue = clamped
            window.orderFrontRegardless()
        }
    }

    func syncScreens() {
        var activeIDs = Set<CGDirectDisplayID>()

        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                continue
            }
            // Apply sub-zero overlay to Built-in screen (or main screen if clamshell)
            if CGDisplayIsBuiltin(id) == 0 && id != CGMainDisplayID() {
                continue
            }
            activeIDs.insert(id)

            let window: NSWindow
            if let existing = windows[id] {
                window = existing
                window.setFrame(screen.frame, display: true)
            } else {
                let w = FullScreenDimWindow(
                    contentRect: screen.frame,
                    styleMask: .borderless,
                    backing: .buffered,
                    defer: false
                )
                w.isReleasedWhenClosed = false
                w.isOpaque = false
                w.hasShadow = false
                w.backgroundColor = .black
                w.ignoresMouseEvents = true
                w.sharingType = .none
                w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
                w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                windows[id] = w
                window = w
            }

            if currentAlpha > 0.001 {
                window.alphaValue = currentAlpha
                window.orderFrontRegardless()
            }
        }

        for (id, window) in windows where !activeIDs.contains(id) {
            window.close()
            windows.removeValue(forKey: id)
        }
    }

    func tearDown() {
        for window in windows.values {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
    }
}
