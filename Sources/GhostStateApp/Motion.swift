import AppKit
import Observation

/// When decorative animation may run. Ghost State lives in the menu bar all day, so its moving
/// parts (the ghost, particle borders, the memory flow) rest whenever nobody can see them:
/// the window hidden, minimised or covered, Ghost State in the background, or Low Power Mode on.
@MainActor @Observable
final class Motion {
    static let shared = Motion()

    /// A Ghost State window is on screen and not covered.
    private(set) var visible = true
    /// Visible, Ghost State is the active app, and Low Power Mode is off: ambient animation may run.
    private(set) var lively = true

    private init() {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                                          NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                                          NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                                          NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
                                          .NSProcessInfoPowerStateDidChange]
        for n in names {
            nc.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Motion.shared.update() }
            }
        }
        update()
    }

    /// Set by `--perf`, which measures screens in windows nobody sees, as if someone were watching.
    var forced: Bool? { didSet { update() } }

    func update() {
        if let f = forced { visible = f; lively = f; return }
        let shown = !NSApp.isHidden && NSApp.windows.contains { w in
            w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible) && w.contentView != nil
        }
        let low = ProcessInfo.processInfo.isLowPowerModeEnabled
        if visible != shown { visible = shown }
        let l = shown && NSApp.isActive && !low
        if lively != l { lively = l }
    }
}
