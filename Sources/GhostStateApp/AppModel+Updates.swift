import AppKit
import GhostCore

extension AppModel {
    /// Ghost State › Check for Updates…: asks GitHub now, and always says what it found.
    func checkForUpdatesFromMenu() {
        guard !checkingForUpdates, !installingUpdate else { return }
        checkingForUpdates = true
        Task {
            let notice: UpdateNotice, release: UpdateCheck.Release?
            switch await checkForUpdates(force: true) {
            case .success(let found):
                release = found
                notice = UpdateNotice(release: found, way: SelfUpdate.way(app: Bundle.main.bundleURL))
            case .failure(let error):
                release = nil
                notice = UpdateNotice(failure: error.localizedDescription)
            }
            checkingForUpdates = false
            let alert = NSAlert()
            alert.messageText = notice.title
            alert.informativeText = notice.detail
            for action in notice.actions {
                let button = alert.addButton(withTitle: action.title)
                if action == .later { button.keyEquivalent = "\u{1b}" }
            }
            NSApp.activate()
            let pressed = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard notice.actions.indices.contains(pressed), let release else { return }
            switch notice.actions[pressed] {
            case .install:
                linkScreen = .overview   // its card shows the download's progress
                installUpdate(release)
            case .whatsNew: open(release.pageURL, else: nil)
            case .download: open(release.downloadURL, else: release.pageURL)
            case .copyCommand(let command):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            case .later, .ok: break
            }
        }
    }

    private func open(_ link: String?, else other: String?) {
        if let url = (link ?? other).flatMap(URL.init(string:)) { NSWorkspace.shared.open(url) }
    }
}
