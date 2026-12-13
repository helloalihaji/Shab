import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import QuartzCore
import os

@MainActor
final class KeyInterceptor {
    static let shared = KeyInterceptor()

    private static let logger = Logger(subsystem: "com.alirezahaji.subdim", category: "KeyInterceptor")

    nonisolated private static let sysDefinedRawType: UInt32 = 14
    nonisolated private static let auxControlSubtype: Int16 = 8
    nonisolated private static let nxBrightnessUp: Int = 2
    nonisolated private static let nxBrightnessDown: Int = 3
    nonisolated private static let mediaKeyBrightnessUp: Int64 = 144
    nonisolated private static let mediaKeyBrightnessDown: Int64 = 145

    private(set) var isTapActive: Bool = false {
        didSet {
            if oldValue != isTapActive {
                onStatusChange?(isTapActive)
            }
        }
    }

    var onStatusChange: ((Bool) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var trustPollTimer: Timer?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []

    private var lastSysEventTime: TimeInterval = 0
    private var lastRawKeyTime: TimeInterval = 0

    private init() {}

    func start() {
        registerFallbackCarbonHotkeys()
        _ = tryStartEventTap()
        startTrustPolling()
    }

    func promptForAccessibility() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    func tryStartEventTap() -> Bool {
        if let eventTap {
            if CGEvent.tapIsEnabled(tap: eventTap) {
                isTapActive = true
                return true
            }
            CGEvent.tapEnable(tap: eventTap, enable: true)
            isTapActive = CGEvent.tapIsEnabled(tap: eventTap)
            return isTapActive
        }

        guard AXIsProcessTrusted() else {
            isTapActive = false
            return false
        }

        let mask = CGEventMask(1 << Self.sysDefinedRawType)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: refcon
        ) else {
            Self.logger.warning("CGEvent.tapCreate returned nil despite AXIsProcessTrusted")
            isTapActive = false
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isTapActive = true
        Self.logger.info("F1/F2 brightness key tap active")
        return true
    }

    private func startTrustPolling() {
        trustPollTimer?.invalidate()
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let trusted = AXIsProcessTrusted()
                if trusted && !self.isTapActive {
                    _ = self.tryStartEventTap()
                } else if !trusted && self.isTapActive {
                    self.tearDownTap()
                }
            }
        }
    }

    private func tearDownTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isTapActive = false
    }

    nonisolated private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let interceptor = Unmanaged<KeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            MainActor.assumeIsolated {
                if let tap = interceptor.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        // Pass through Cmd/Ctrl combos like Cmd+F1 (Mirror Displays)
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            return Unmanaged.passUnretained(event)
        }
        let isFine = flags.contains(.maskAlternate) && flags.contains(.maskShift)

        if type == .keyDown {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard keyCode == KeyInterceptor.mediaKeyBrightnessUp
                || keyCode == KeyInterceptor.mediaKeyBrightnessDown else {
                return Unmanaged.passUnretained(event)
            }
            let isUp = (keyCode == KeyInterceptor.mediaKeyBrightnessUp)
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                guard now - interceptor.lastSysEventTime >= 0.045 else { return }
                interceptor.lastRawKeyTime = now
                if isUp {
                    BrightnessController.shared.stepUp(fine: isFine)
                } else {
                    BrightnessController.shared.stepDown(fine: isFine)
                }
            }
            return nil
        }

        guard type.rawValue == KeyInterceptor.sysDefinedRawType,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == KeyInterceptor.auxControlSubtype else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let nxKey = (data1 & 0xFFFF0000) >> 16
        let keyState = (data1 & 0xFF00) >> 8

        guard nxKey == KeyInterceptor.nxBrightnessUp
            || nxKey == KeyInterceptor.nxBrightnessDown else {
            return Unmanaged.passUnretained(event)
        }

        // Consume both keyDown (0x0A) and keyUp (0x0B) so macOS native OSD/backlight never fires
        guard keyState == 0x0A else {
            return nil
        }

        let isUp = (nxKey == KeyInterceptor.nxBrightnessUp)
        MainActor.assumeIsolated {
            let now = CACurrentMediaTime()
            guard now - interceptor.lastRawKeyTime >= 0.045 else { return }
            interceptor.lastSysEventTime = now
            if isUp {
                BrightnessController.shared.stepUp(fine: isFine)
            } else {
                BrightnessController.shared.stepDown(fine: isFine)
            }
        }
        return nil
    }

    private func registerFallbackCarbonHotkeys() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonHotKeyCallback,
            1,
            &spec,
            nil,
            &hotKeyHandlerRef
        )

        let mods = UInt32(controlKey | optionKey)
        let bindings: [(UInt32, UInt32)] = [
            (UInt32(kVK_F1), 1),      // Ctrl+Opt+F1 -> Down
            (UInt32(kVK_F2), 2),      // Ctrl+Opt+F2 -> Up
            (UInt32(kVK_ANSI_0), 3)   // Ctrl+Opt+0  -> Reset to safe 25%
        ]
        for (vk, idNum) in bindings {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: 0x5342444D, id: idNum)
            if RegisterEventHotKey(vk, mods, hkID, GetApplicationEventTarget(), 0, &ref) == noErr,
               let ref {
                hotKeyRefs.append(ref)
            }
        }
    }

    nonisolated private static let carbonHotKeyCallback: EventHandlerUPP = { _, event, _ in
        guard let event else { return noErr }
        var hkID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hkID
        )
        guard status == noErr else { return noErr }

        let id = hkID.id
        Task { @MainActor in
            switch id {
            case 1: BrightnessController.shared.stepDown(fine: false)
            case 2: BrightnessController.shared.stepUp(fine: false)
            case 3: BrightnessController.shared.setLevel(0.25, showHUD: true)
            default: break
            }
        }
        return noErr
    }
}
