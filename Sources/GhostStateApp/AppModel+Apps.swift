import AppKit
import GhostCore
import UserNotifications

/// Other apps' memory: what each uses, which ones to suggest quitting to make room for a model,
/// and quitting them politely (as if chosen from their own menu, so they ask to save first).
extension AppModel {
    struct PressureNotice: Equatable {
        var model: String
        var apps: [AppUsage]
        var freesBytes: UInt64
    }

    /// Apps the person asked never to be suggested.
    var keepApps: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "keepApps") ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: "keepApps") }
    }

    /// Remembers when each app was last brought to the front, so apps in use are not suggested.
    func watchApps() {
        guard appWatcher == nil else { return }
        if let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier { appLastActive[id] = Date() }
        appWatcher = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                       object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                // Switching away from an app also counts as having used it just now.
                if let prev = NSWorkspace.shared.menuBarOwningApplication?.bundleIdentifier { self?.appLastActive[prev] = Date() }
                if let id { self?.appLastActive[id] = Date() }
            }
        }
    }

    /// Reads every app's memory (off the main thread; about 20 ms).
    func refreshApps() async {
        let engines = Set(engines.compactMap { $0.run?.pid }.filter { $0 > 0 })
        // Root's agents and WindowServer are read through `top` (about half a second), once a minute.
        if Date().timeIntervalSince(otherUsersRead) > 60 {
            otherUsersRead = Date()
            otherUsersMemory = await Task.detached(priority: .utility) { AppMemory.otherUsersFootprints() }.value
        }
        let others = otherUsersMemory
        let apps = await Task.detached(priority: .utility) { AppMemory.snapshot(excluding: engines, otherUsers: others) }.value
        appUsage = apps
        appsUpdated = Date()
    }

    /// The share of an app's figure that quitting it frees right now (see `QuitAdvice.reclaimShare`).
    var reclaimShare: Double {
        guard let m = memory ?? state?.system else { return 0.6 }
        return QuitAdvice.reclaimShare(memory: m, apps: appUsage)
    }

    func reclaimable(_ app: AppUsage) -> UInt64 { QuitAdvice.reclaimable(app, share: reclaimShare) }

    /// Apps to suggest quitting: big, not in front, not used in the last 5 minutes, not kept.
    /// With `need`, just enough of them to free that much.
    func quitSuggestions(need: UInt64? = nil) -> [AppUsage] {
        let running = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier))
        let candidates = appUsage.filter { $0.bundleID.map(running.contains) ?? false }
            .map { QuitAdvice.Candidate(app: $0, lastActive: $0.bundleID.flatMap { appLastActive[$0] }) }
        // Ghost State in front means the person is here, not in the app they used before.
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return QuitAdvice.suggest(candidates, frontmost: front == Bundle.main.bundleIdentifier ? nil : front,
                                  keep: keepApps, need: need, share: reclaimShare)
    }

    /// What to free for `fit` to fit with room to spare, when quitting apps could do it (see QuitAdvice.need).
    func shortfall(_ fit: FitEstimate) -> UInt64? {
        guard let total = memory?.totalBytes ?? state?.system.totalBytes else { return nil }
        return QuitAdvice.need(fit, totalBytes: total)
    }

    /// Asks the app to quit, as its own Quit command would: it can ask to save, or decline.
    func quit(_ app: AppUsage) {
        guard let id = app.bundleID else { return }
        for r in NSRunningApplication.runningApplications(withBundleIdentifier: id) { r.terminate() }
        Task {
            try? await Task.sleep(for: .seconds(3))
            await refreshApps()
        }
    }

    func setKeep(_ app: AppUsage, _ keep: Bool) {
        guard let id = app.bundleID else { return }
        var k = keepApps
        if keep { k.insert(id) } else { k.remove(id) }
        keepApps = k
        if let n = pressureNotice { pressureNotice = PressureNotice(model: n.model, apps: n.apps.filter { $0.bundleID != id }, freesBytes: n.freesBytes) }
    }

    /// Memory short while a model runs: say what quitting would free, in the app and (once an hour) as a notification.
    func checkPressure(_ s: ServiceState) {
        let short = s.system.pressure == .warning || s.system.pressure == .critical
        guard short, let model = runningEngine?.run?.modelName else {
            if pressureNotice != nil { pressureNotice = nil }
            return
        }
        if appsUpdated.map({ Date().timeIntervalSince($0) > 20 }) ?? true {
            Task { await refreshApps(); updatePressureNotice(model: model) }
        } else {
            updatePressureNotice(model: model)
        }
    }

    private func updatePressureNotice(model: String) {
        let apps = quitSuggestions()
        let frees = apps.reduce(UInt64(0)) { $0 + reclaimable($1) }
        let notice = apps.isEmpty || frees < 512 << 20 ? nil : PressureNotice(model: model, apps: apps, freesBytes: frees)
        if pressureNotice != notice { pressureNotice = notice }
        guard let notice, Self.isBundled, !NSApp.isActive,
              pressureNotifiedAt.map({ Date().timeIntervalSince($0) > 3600 }) ?? true,
              UserDefaults.standard.object(forKey: "notifyMemory") as? Bool ?? true else { return }
        pressureNotifiedAt = Date()
        let content = UNMutableNotificationContent()
        content.title = "Memory is short while \(notice.model) runs"
        content.body = "Quitting \(Self.names(notice.apps)) would free about \(Fmt.memory(notice.freesBytes)). Open Ghost State to choose."
        if !AppModel.isTooling { UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "memory-pressure", content: content, trigger: nil)) }
    }

    /// "Teams", "Teams and Slack", "Chrome, Teams and Slack".
    static func names(_ apps: [AppUsage]) -> String {
        let n = apps.map(\.name)
        switch n.count {
        case 0: return ""
        case 1: return n[0]
        default: return n.dropLast().joined(separator: ", ") + " and " + n.last!
        }
    }
}
