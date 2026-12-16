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
do { service = try GhostService(stateDirectory: stateDir) } catch { fail("cannot open \(stateDir.path): \(error.localizedDescription)") }
await service.restore()
await service.startBackgroundWork()

let configuredPort = await service.configuredPort()
let port = Int(arg("--port") ?? "") ?? configuredPort
let server = HTTPServer(port: UInt16(port)) { req in await service.handle(req) }
let bound: UInt16
do { bound = try server.start() } catch {
    fail(Ports.isOpen(port) ? "port \(port) is used by \(PortOwner.describe(port))" : "cannot listen on port \(port): \(error.localizedDescription)")
}
await service.setBoundPort(Int(bound))

// The model router: one OpenAI/Anthropic-compatible address for every model. Optional: if its
// port is taken, the helper still runs and says why.
let router = ModelRouter(service: service)
let routerPort = await service.currentConfig().routerPort ?? ModelRouter.defaultPort
let routerServer = HTTPServer(port: UInt16(routerPort), bodyLimit: 64 << 20) { req in await router.handle(req) }
var routerBound: Int? = nil
do { routerBound = Int(try routerServer.start()) } catch {
    print("model router not started: port \(routerPort) is " + (Ports.isOpen(routerPort) ? "used by \(PortOwner.describe(routerPort))" : "unavailable: \(error.localizedDescription)"))
}

do {
    try Files.writeAtomically(try GhostJSON.encoder(pretty: true).encode(HelperInfo(port: Int(bound), pid: getpid(), version: ghostStateVersion,
                                                                                    routerPort: routerBound)), to: infoURL)
} catch { fail("cannot write \(infoURL.path): \(error.localizedDescription)") }
print("ghoststated \(ghostStateVersion) listening on 127.0.0.1:\(bound), state in \(stateDir.path)")
if let routerBound { print("model router on http://127.0.0.1:\(routerBound)/v1") }

// Clean shutdown on SIGTERM / SIGINT: remove helper.json, leave engines running.
// (Declared before use: top-level code in main.swift runs strictly in order.)
nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        server.stop()
        routerServer.stop()
        if let data = try? Data(contentsOf: infoURL), let info = try? GhostJSON.decoder().decode(HelperInfo.self, from: data), info.pid == getpid() {
            try? FileManager.default.removeItem(at: infoURL)
        }
        print("ghoststated stopped (engines left running)")
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}
// Top-level code here is async, where dispatchMain() traps; park the main task instead.
// The main queue keeps running signal handlers and server callbacks.
while true { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
