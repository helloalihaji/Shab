import AppKit
import ApplicationServices
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var activityToken: NSObjectProtocol?
    private var sigtermSource: DispatchSourceSignal?
    private var sigintSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination("SubDim brightness key listener")
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Low-latency F1/F2 sub-zero brightness control"
        )

        setupSignalHandlers()
        BrightnessController.shared.start()
        KeyInterceptor.shared.start()
        MenuBarController.shared.setup()

        if !AXIsProcessTrusted() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                KeyInterceptor.shared.promptForAccessibility()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        BrightnessController.shared.shutdown()
    }

    private func setupSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler {
            MainActor.assumeIsolated {
                BrightnessController.shared.shutdown()
                NSApplication.shared.terminate(nil)
            }
        }
        term.resume()
        sigtermSource = term

        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intr.setEventHandler {
            MainActor.assumeIsolated {
                BrightnessController.shared.shutdown()
                NSApplication.shared.terminate(nil)
            }
        }
        intr.resume()
        sigintSource = intr
    }
}

@main
@MainActor
enum SubDimApp {
    private static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}
