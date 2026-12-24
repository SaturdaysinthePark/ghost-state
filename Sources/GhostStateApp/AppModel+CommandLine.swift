import AppKit
import GhostCore

/// "Install Command Line Tool…": the `ghoststate` command on PATH for a disk-image install.
extension AppModel {
    /// The `ghoststate` inside this app (beside the app's own program, as in a development build).
    var bundledTool: String {
        (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("ghoststate").path
    }

    var commandLineStatus: CommandLineTool.Status { CommandLineTool.status(tool: bundledTool) }

    /// What to type: the short command once it is on PATH, else the full path inside the app.
    var commandLineName: String {
        commandLineStatus == .installed ? "ghoststate" : "\"\(bundledTool)\""
    }

    /// Asks first, then links /usr/local/bin/ghoststate to this app's tool: directly when that
    /// folder is writable, else through macOS's administrator prompt.
    func installCommandLineTool() {
        let link = CommandLineTool.defaultLink, tool = bundledTool
        if case .occupied(let what) = CommandLineTool.status(link: link, tool: tool) {
            report(CommandLineTool.ToolError.occupied(what)); return
        }
        guard confirm(title: "Install the ghoststate command?",
                      text: "Ghost State will make \(link) a link to the command inside this app, so `ghoststate` works in any Terminal window.\n\nIf that folder needs it, macOS asks for an administrator password.",
                      button: "Install") else { return }
        do { try CommandLineTool.install(link: link, tool: tool) }
        catch { runAsAdministrator(CommandLineTool.privilegedScript(installing: true, link: link, tool: tool)) }
    }

    /// Asks first, then removes the link (only when it is Ghost State's).
    func removeCommandLineTool() {
        let link = CommandLineTool.defaultLink, tool = bundledTool
        guard confirm(title: "Remove the ghoststate command?", text: "Ghost State will remove the link at \(link). The app is not changed.",
                      button: "Remove") else { return }
        do { try CommandLineTool.remove(link: link, tool: tool) }
        catch let e as CommandLineTool.ToolError { report(e) }
        catch { runAsAdministrator(CommandLineTool.privilegedScript(installing: false, link: link, tool: tool)) }
    }

    private func confirm(title: String, text: String, button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Settings › GPU memory limit; nil puts macOS's own back. macOS asks for the password.
    func setGPULimit(gigabytes: Int?) { runAsAdministrator(GPUMemory.appleScript(gigabytes: gigabytes), failed: "The GPU memory limit could not be changed") }

    private func runAsAdministrator(_ source: String, failed: String = "The command could not be installed") {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        // -128: the person cancelled macOS's password prompt.
        if let error, (error[NSAppleScript.errorNumber] as? Int) != -128 {
            alert = "\(failed): \(error[NSAppleScript.errorMessage] as? String ?? "unknown error")"
        }
    }
}
