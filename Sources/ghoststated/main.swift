import Darwin
import Foundation
import GhostCore

// ghoststated: the Ghost State background helper. Owns engine processes and serves the local API.
// Engines deliberately keep running when the helper exits; the next helper re-adopts them.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ghoststated: \(message)\n".utf8)); exit(1)
}
func arg(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}
setvbuf(stdout, nil, _IOLBF, 0)

let stateDir = arg("--state-dir").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? GhostPaths.defaultStateDirectory
let infoURL = stateDir.appendingPathComponent("helper.json")

// One helper per state directory.
if let data = try? Data(contentsOf: infoURL), let info = try? GhostJSON.decoder().decode(HelperInfo.self, from: data),
   info.pid != getpid(), Processes.isAlive(info.pid), Ports.isOpen(info.port) {
    fail("already running (pid \(info.pid), port \(info.port))")
}

let service: GhostService
// Only with a state folder of its own, for tests: another address in place of huggingface.co.
let testHub = ProcessInfo.processInfo.environment["GHOSTSTATE_HOME"] == nil ? nil : ProcessInfo.processInfo.environment["GHOSTSTATE_TEST_HUB"].flatMap(URL.init(string:))
let testGitHub = ProcessInfo.processInfo.environment["GHOSTSTATE_HOME"] == nil ? nil : ProcessInfo.processInfo.environment["GHOSTSTATE_TEST_GITHUB"].flatMap(URL.init(string:))
do { service = try GhostService(stateDirectory: stateDir, hubBase: testHub ?? Hub.defaultBase, gitHub: testGitHub ?? EngineLink.gitHub) } catch { fail("cannot open \(stateDir.path): \(error.localizedDescription)") }
await service.restore()
await service.startBackgroundWork()

let configuredPort = await service.configuredPort()
let port = Int(arg("--port") ?? "") ?? configuredPort
guard let listenPort = UInt16(exactly: port), port > 0 || arg("--port") != nil else { fail("\(port) is not a port (1 to 65535)") }
let server = HTTPServer(port: listenPort) { req in await service.handle(req) }
let bound: UInt16
do { bound = try server.start() } catch {
    fail(Ports.isOpen(port) ? "port \(port) is used by \(PortOwner.describe(port))" : "cannot listen on port \(port): \(error.localizedDescription)")
}
await service.setBoundPort(Int(bound))

// The model router: one OpenAI/Anthropic-compatible address for every model. Optional: if its
// port is taken, the helper still runs and says why. It listens on 127.0.0.1 only, unless sharing on
// the network is turned on (then on every interface, and other devices must send the network key).
let router = ModelRouter(service: service)
let routerServer = LockedBox<HTTPServer?>(nil)
let helperPort = Int(bound)
// Which build this is: the app restarts a helper whose program file has since been replaced.
let selfPath = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
let selfModified = Files.modificationTime(atPath: selfPath)
@Sendable func writeHelperInfo(routerPort: Int?) {
    try? Files.writeAtomically(try GhostJSON.encoder(pretty: true).encode(HelperInfo(port: helperPort, pid: getpid(), version: ghostStateVersion,
                                                                                    routerPort: routerPort, executable: selfPath, executableModified: selfModified)), to: infoURL)
}
@Sendable func listenRouter(port: Int, share: Bool) async -> String? {
    routerServer.get()?.stop()
    routerServer.set(nil)
    guard let listenPort = UInt16(exactly: port) else {
        let why = "\(port) is not a port (1 to 65535)"
        await service.setRouterListening(port: nil, error: why)
        writeHelperInfo(routerPort: nil)
        return why
    }
    let server = HTTPServer(host: share ? "0.0.0.0" : "127.0.0.1", port: listenPort, bodyLimit: 64 << 20,
                            admit: { await router.refusal($0) }, hangUpCancels: ModelRouter.hangUpCancels) { req in await router.handle(req) }
    do {
        let b = Int(try server.start())
        routerServer.set(server)
        await service.setRouterListening(port: b, error: nil)
        writeHelperInfo(routerPort: b)
        print("model router on http://\(share ? "0.0.0.0" : "127.0.0.1"):\(b)/v1\(share ? " (shared on the network; key required)" : "")")
        return nil
    } catch {
        let why = "Port \(port) is " + (Ports.isOpen(port) ? "used by \(PortOwner.describe(port))" : "unavailable: \(error.localizedDescription)")
        await service.setRouterListening(port: nil, error: why)
        writeHelperInfo(routerPort: nil)
        print("model router not started: \(why)")
        return why
    }
}
let startCfg = await service.currentConfig()
_ = await listenRouter(port: startCfg.routerPort ?? ModelRouter.defaultPort, share: startCfg.routerShareOnNetwork == true)
await service.setRouterRestarter { port, share in await listenRouter(port: port, share: share) }
print("ghoststated \(ghostStateVersion) listening on 127.0.0.1:\(bound), state in \(stateDir.path)")

// Clean shutdown on SIGTERM / SIGINT: stop taking requests, remove helper.json, let answers being
// streamed finish (at most 30 s; a second signal ends it at once), leave engines running.
// (Declared before use: top-level code in main.swift runs strictly in order.)
nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []
nonisolated(unsafe) var stopping = false
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        if stopping { print("ghoststated stopped at once (engines left running)"); exit(0) }
        stopping = true
        // Listeners close now (a new helper can take the ports); connections already open carry on.
        server.stop()
        routerServer.get()?.stop()
        if let data = try? Data(contentsOf: infoURL), let info = try? GhostJSON.decoder().decode(HelperInfo.self, from: data), info.pid == getpid() {
            try? FileManager.default.removeItem(at: infoURL)
        }
        Task {
            let left = await service.drain(timeout: 30)
            print(left == 0 ? "ghoststated stopped (engines left running)"
                            : "ghoststated stopped with \(left) answer(s) still streaming (engines left running)")
            exit(0)
        }
    }
    source.resume()
    signalSources.append(source)
}
// Top-level code here is async, where dispatchMain() traps; park the main task instead.
// The main queue keeps running signal handlers and server callbacks.
while true { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
