import Foundation
import CoreGraphics
import ApplicationServices
import QuartzCore
import Cocoa

class InputHandler {
    let stateMachine: StateMachine
    private var keyMonitor: Any?
    private var trustPollTimer: Timer?
    weak var nikxelView: NikxelView?

    init(stateMachine: StateMachine) {
        self.stateMachine = stateMachine
    }

    func startMonitoring() {
 
 
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        if trusted {
            installEventTap()
        } else {
            startWaitingForTrust()
        }
    }

    func stopMonitoring() {
        trustPollTimer?.invalidate()
        trustPollTimer = nil
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }

    private func installEventTap() {
        guard keyMonitor == nil else { return }
        // A passive global monitor, not an active CGEvent tap: it only watches, so no keystroke or click ever
        // waits on Nikxel. An active tap whose Accessibility grant went away (tccutil reset from the permission
        // bubble) left every click and key on the Mac swallowed until Nikxel quit.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            self?.stateMachine.triggerTyping()
            self?.nikxelView?.recordKeystroke()
        }
    }

    private func startWaitingForTrust() {
        guard trustPollTimer == nil else { return }
        // Polls AXIsProcessTrusted() every 2 s. As soon as the user flips the switch
        // in System Settings, we install the event tap — no app restart needed.
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if AXIsProcessTrusted() {
                self.trustPollTimer?.invalidate()
                self.trustPollTimer = nil
                self.installEventTap()
            }
        }
    }

}
