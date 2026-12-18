import Darwin
import Foundation
import GhostCore

// ghoststate-apple: Apple's on-device model (macOS 26+) behind the OpenAI chat API, on 127.0.0.1.
// Ghost State starts and stops it like any engine. `--status` prints whether the model can run.

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments

if args.contains("--status") {
    let s = AppleOnDevice.status()
    print(String(decoding: (try? GhostJSON.encoder(pretty: true).encode(s)) ?? Data(), as: UTF8.self))
    exit(s.available ? 0 : 1)
}

let port = args.firstIndex(of: "--port").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil } ?? 8790

#if canImport(FoundationModels)
if #available(macOS 26.0, *) {
    let status = AppleOnDevice.status()
    guard status.available else {
        FileHandle.standardError.write(Data("ghoststate-apple: \(status.reason ?? "Apple's model is not available")\n".utf8))
        exit(2)
    }
    let server = HTTPServer(port: UInt16(port), bodyLimit: 8 << 20) { await AppleOnDeviceServer.handle($0) }
    do {
        let bound = try server.start()
        print("Apple on-device model (about \(status.contextTokens) tokens of context) on http://127.0.0.1:\(bound)/v1")
    } catch {
        FileHandle.standardError.write(Data("ghoststate-apple: cannot listen on port \(port): \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    while true { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
}
#endif
FileHandle.standardError.write(Data("ghoststate-apple: not serving on port \(port): \(AppleOnDevice.status().reason ?? "needs macOS 26")\n".utf8))
exit(2)
