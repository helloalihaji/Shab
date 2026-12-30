import AppKit

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    static let shared = MenuBarController()

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private let slider = NSSlider(value: 0.5, minValue: -1.0, maxValue: 1.0, target: nil, action: nil)
    private let readoutLabel = NSTextField(labelWithString: "50%")
    private let accessItem = NSMenuItem(title: "", action: #selector(openAccessibility), keyEquivalent: "")
    private var overlayMethodItem = NSMenuItem()
    private var gammaMethodItem = NSMenuItem()
    private var scrollMonitor: Any?

    private override init() {
        super.init()
    }

    func setup() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = item
        menu.delegate = self
        buildMenu()
        item.menu = menu

        updateIconAndLabels(level: BrightnessController.shared.level)
        updateAccessStatus(active: KeyInterceptor.shared.isTapActive)

        BrightnessController.shared.onChange = { [weak self] newLevel in
            self?.updateIconAndLabels(level: newLevel)
        }
        KeyInterceptor.shared.onStatusChange = { [weak self] active in
            self?.updateAccessStatus(active: active)
        }

        // Allow scrolling directly on the Menu Bar icon to adjust brightness smoothly
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  let buttonWindow = self.statusItem?.button?.window,
                  event.window == buttonWindow else {
                return event
            }
            let dy = event.scrollingDeltaY
            guard abs(dy) > 0.05 else { return event }
            BrightnessController.shared.syncFromHardware()
            let scale: Double = event.hasPreciseScrollingDeltas ? 0.004 : 0.03
            let next = BrightnessController.shared.level + Double(dy) * scale
            BrightnessController.shared.setLevel(next, showHUD: true)
            return nil
        }
    }

    private func buildMenu() {
        let sliderContainer = NSView(frame: NSRect(x: 0, y: 0, width: 256, height: 58))

        let titleLabel = NSTextField(labelWithString: "Shab Brightness")
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.frame = NSRect(x: 16, y: 34, width: 140, height: 18)

        readoutLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        readoutLabel.alignment = .right
        readoutLabel.textColor = .secondaryLabelColor
        readoutLabel.frame = NSRect(x: 156, y: 34, width: 84, height: 18)

        slider.target = self
        slider.action = #selector(sliderChanged(_:))
        slider.isContinuous = true
        slider.numberOfTickMarks = 3
        slider.allowsTickMarkValuesOnly = false
        slider.frame = NSRect(x: 16, y: 8, width: 224, height: 22)

        sliderContainer.addSubview(titleLabel)
        sliderContainer.addSubview(readoutLabel)
        sliderContainer.addSubview(slider)

        let sliderItem = NSMenuItem()
        sliderItem.view = sliderContainer
        menu.addItem(sliderItem)
        menu.addItem(.separator())

        accessItem.target = self
        menu.addItem(accessItem)
        menu.addItem(.separator())

        let presets: [(String, Double)] = [
            ("🌑 تاریکی عمیق شب (Sub -85%)", -0.85),
            ("🌙 مطالعه در اتاق تاریک (Sub -45%)", -0.45),
            ("🔅 کفِ استاندارد مک (1% امن)", 0.0),
            ("🌤 نور ملایم (30%)", 0.30),
            ("☀️ نور کامل (100%)", 1.0)
        ]
        for (idx, preset) in presets.enumerated() {
            let m = NSMenuItem(title: preset.0, action: #selector(applyPreset(_:)), keyEquivalent: "")
            m.target = self
            m.tag = idx
            m.representedObject = NSNumber(value: preset.1)
            menu.addItem(m)
        }

        menu.addItem(.separator())

        let methodMenu = NSMenu()
        overlayMethodItem = NSMenuItem(
            title: "Overlay (سازگار با Night Shift و اسکرین‌شات)",
            action: #selector(selectOverlayMethod),
            keyEquivalent: ""
        )
        overlayMethodItem.target = self
        gammaMethodItem = NSMenuItem(
            title: "Gamma (تغییر جدول رنگ GPU)",
            action: #selector(selectGammaMethod),
            keyEquivalent: ""
        )
        gammaMethodItem.target = self
        methodMenu.addItem(overlayMethodItem)
        methodMenu.addItem(gammaMethodItem)

        let methodParent = NSMenuItem(title: "روش تاریک‌سازی زیر صفر", action: nil, keyEquivalent: "")
        methodParent.submenu = methodMenu
        menu.addItem(methodParent)

        let hintItem = NSMenuItem(title: "کلیدها: F1/F2 • ریز: ⌥⇧F1/F2 • ریست: ⌃⌥0", action: nil, keyEquivalent: "")
        hintItem.isEnabled = false
        menu.addItem(hintItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "خروج از Shab", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func menuWillOpen(_ menu: NSMenu) {
        BrightnessController.shared.syncFromHardware()
        updateIconAndLabels(level: BrightnessController.shared.level)
        updateAccessStatus(active: KeyInterceptor.shared.isTapActive)
        overlayMethodItem.state = (BrightnessController.shared.method == .overlay) ? .on : .off
        gammaMethodItem.state = (BrightnessController.shared.method == .gamma) ? .on : .off
    }

    private func updateIconAndLabels(level: Double) {
        slider.doubleValue = level
        let symbolName: String
        if level < -0.0005 {
            symbolName = "moon.stars.fill"
            let pct = Int(round(-level * 100.0))
            readoutLabel.stringValue = "Sub -\(pct)%"
        } else if level <= 0.005 {
            symbolName = "sun.min.fill"
            readoutLabel.stringValue = "1% Min"
        } else {
            symbolName = level < 0.4 ? "sun.min.fill" : "sun.max.fill"
            let pct = max(1, Int(round(level * 100.0)))
            readoutLabel.stringValue = "\(pct)%"
        }

        if let button = statusItem?.button {
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Shab")
            img?.isTemplate = true
            button.image = img
        }
    }

    private func updateAccessStatus(active: Bool) {
        if active {
            accessItem.title = "✅ کلیدهای F1 / F2 فعال هستند"
            accessItem.action = nil
            accessItem.isEnabled = false
        } else {
            accessItem.title = "⚠️ فعال‌سازی کلیدهای F1 / F2 (کلیک کنید)..."
            accessItem.action = #selector(openAccessibility)
            accessItem.isEnabled = true
        }
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        var val = sender.doubleValue
        if abs(val) < 0.035 { val = 0.0; sender.doubleValue = 0.0 }
        BrightnessController.shared.setLevel(val, showHUD: false)
    }

    @objc private func applyPreset(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        BrightnessController.shared.setLevel(num.doubleValue, showHUD: true)
    }

    @objc private func selectOverlayMethod() {
        BrightnessController.shared.method = .overlay
    }

    @objc private func selectGammaMethod() {
        BrightnessController.shared.method = .gamma
    }

    @objc private func openAccessibility() {
        KeyInterceptor.shared.promptForAccessibility()
    }

    @objc private func quitApp() {
        BrightnessController.shared.shutdown()
        NSApplication.shared.terminate(nil)
    }
}
