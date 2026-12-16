import Foundation

/// A minimal test harness that needs nothing beyond the Swift toolchain.
/// Each check is a named async closure; `expect` records failures with file and line.
final class Results: @unchecked Sendable {
    static let shared = Results()
    private let lock = NSLock()
    private var failures: [String] = []
    private var current = ""
    private var passed = 0
    private var failed = 0

    func begin(_ name: String) { lock.withLock { current = name } }
    func fail(_ message: String) { lock.withLock { failures.append("  ✗ \(current): \(message)") } }
    func finishCheck(ok: Bool) { lock.withLock { if ok { passed += 1 } else { failed += 1 } } }
    func failureCount() -> Int { lock.withLock { failures.count } }
    func summary() -> (Int, Int, [String]) { lock.withLock { (passed, failed, failures) } }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "",
            file: StaticString = #fileID, line: UInt = #line) {
    if !condition() { Results.shared.fail("\(file):\(line) \(message())") }
}

func expectEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #fileID, line: UInt = #line) {
    if a != b { Results.shared.fail("\(file):\(line) expected \(b), got \(a)") }
}

typealias Check = (name: String, body: () async throws -> Void)

func runChecks(_ checks: [Check], filter: String?) async -> Int32 {
    for check in checks where filter == nil || check.name.localizedCaseInsensitiveContains(filter!) {
        let before = Results.shared.failureCount()
        Results.shared.begin(check.name)
        do { try await check.body() } catch { Results.shared.fail("threw \(error)") }
        let ok = Results.shared.failureCount() == before
        Results.shared.finishCheck(ok: ok)
        print(ok ? "✓ \(check.name)" : "✗ \(check.name)")
    }
    let (passed, failed, failures) = Results.shared.summary()
    if !failures.isEmpty { print("\nFailures:\n" + failures.joined(separator: "\n")) }
    print("\n\(passed) passed, \(failed) failed")
    return failed == 0 ? 0 : 1
}

/// A fresh temporary directory, removed when the process exits.
func tempDir() -> String {
    let dir = NSTemporaryDirectory() + "ghoststate-checks-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

func writeFile(_ path: String, bytes: Int) {
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: Data(repeating: 120, count: bytes))
}
