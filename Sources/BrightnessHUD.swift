import AppKit
import QuartzCore

private final class HUDChicletBarView: NSView {
    var fraction: Double = 0.5 { didSet { needsDisplay = true } }
    var isSubZero: Bool = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let total = 16
        let gap: CGFloat = 3.0
        let totalGaps = gap * CGFloat(total - 1)
        let segWidth = (bounds.width - totalGaps) / CGFloat(total)
        let segHeight: CGFloat = 6.0
        let y = (bounds.height - segHeight) / 2.0

        let filledExact = max(0.0, min(1.0, fraction)) * Double(total)

        let activeColor: NSColor = isSubZero
            ? NSColor(calibratedRed: 1.0, green: 0.58, blue: 0.22, alpha: 0.95)
            : NSColor(calibratedWhite: 0.96, alpha: 0.95)
        let trackColor = NSColor(calibratedWhite: 1.0, alpha: 0.14)

        for i in 0..<total {
            let x = CGFloat(i) * (segWidth + gap)
            let rect = NSRect(x: x, y: y, width: segWidth, height: segHeight)
            let bgPath = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            trackColor.setFill()
            bgPath.fill()

            let cellFill = max(0.0, min(1.0, filledExact - Double(i)))
            if cellFill > 0.01 {
                let fillRect = NSRect(x: x, y: y, width: segWidth * CGFloat(cellFill), height: segHeight)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 2, yRadius: 2)
                activeColor.setFill()
                fillPath.fill()
            }
        }
    }
}

@MainActor
final class BrightnessHUD {
    static let shared = BrightnessHUD()

    private var panel: NSPanel?
    private let iconView = NSImageView()
    private let barView = HUDChicletBarView()
    private let valueLabel = NSTextField(labelWithString: "")
    private var hideWorkItem: DispatchWorkItem?

    private init() {}

    func present(level: Double) {
        ensurePanel()
        guard let panel else { return }

        let subZero = level < -0.0005
        barView.isSubZero = subZero

        if subZero {
            // Map [-1.0 ... 0.0] -> [0.04 ... 1.0] so pressing F1 moves bar down/left smoothly
            let remaining = max(0.04, 1.0 + level)
            barView.fraction = remaining
            let subPct = Int(round(-level * 100.0))
            valueLabel.stringValue = "Sub -\(subPct)%"
            valueLabel.textColor = NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.30, alpha: 0.95)
            iconView.image = NSImage(systemSymbolName: "moon.stars.fill", accessibilityDescription: "Sub-Zero")
            iconView.contentTintColor = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.25, alpha: 0.95)
        } else if level <= 0.005 {
            barView.fraction = 0.03
            valueLabel.stringValue = "1% Min"
            valueLabel.textColor = NSColor(calibratedWhite: 0.88, alpha: 0.95)
            iconView.image = NSImage(systemSymbolName: "sun.min.fill", accessibilityDescription: "Minimum")
            iconView.contentTintColor = NSColor(calibratedWhite: 0.90, alpha: 0.95)
        } else {
            barView.fraction = level
            let pct = max(1, Int(round(level * 100.0)))
            valueLabel.stringValue = "\(pct)%"
            valueLabel.textColor = NSColor(calibratedWhite: 0.95, alpha: 0.95)
            let sym = level < 0.35 ? "sun.min.fill" : "sun.max.fill"
            iconView.image = NSImage(systemSymbolName: sym, accessibilityDescription: "Brightness")
            iconView.contentTintColor = NSColor(calibratedWhite: 0.95, alpha: 0.95)
        }

        // Keep HUD gentle on dark-adapted eyes when deep in sub-zero
        let targetAlpha: CGFloat = subZero ? CGFloat(max(0.55, 1.0 + level * 0.40)) : 0.96

        positionPanel(panel)
        panel.alphaValue = targetAlpha
        panel.orderFrontRegardless()

        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak panel] in
            guard let panel else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                panel.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in
                    if panel.alphaValue <= 0.02 {
                        panel.orderOut(nil)
                    }
                }
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: item)
    }

    private func ensurePanel() {
        guard panel == nil else { return }

        let width: CGFloat = 268
        let height: CGFloat = 44
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isReleasedWhenClosed = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.sharingType = .none
        p.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedRed: 0.09, green: 0.09, blue: 0.11, alpha: 0.90).cgColor
        container.layer?.cornerRadius = 22
        container.layer?.borderWidth = 0.8
        container.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.14).cgColor

        iconView.frame = NSRect(x: 15, y: 12, width: 20, height: 20)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)

        barView.frame = NSRect(x: 43, y: 12, width: 152, height: 20)

        valueLabel.frame = NSRect(x: 200, y: 13, width: 56, height: 18)
        valueLabel.alignment = .right
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)

        container.addSubview(iconView)
        container.addSubview(barView)
        container.addSubview(valueLabel)
        p.contentView = container
        self.panel = p
    }

    private func positionPanel(_ panel: NSPanel) {
        let targetScreen = NSScreen.screens.first { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                return false
            }
            return CGDisplayIsBuiltin(id) != 0
        } ?? NSScreen.main

        guard let screen = targetScreen else { return }
        let sf = screen.frame
        let pf = panel.frame
        let x = sf.midX - pf.width / 2.0
        let y = sf.minY + 68.0
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
