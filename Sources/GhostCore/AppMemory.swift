import Darwin
import Foundation

/// What a group of apps is, for the "What's using memory" chart.
public enum AppCategory: String, Codable, Sendable, CaseIterable {
    case browsers, office, communication, creative, developer, other, background

    public var title: String {
        switch self {
        case .browsers: "Browsers"
        case .office: "Office and documents"
        case .communication: "Communication"
        case .creative: "Creative"
        case .developer: "Developer tools"
        case .other: "Other apps"
        case .background: "Background processes"
        }
    }
}

/// One app's memory: every process inside its bundle (Chrome's dozens of helpers count as Chrome).
public struct AppUsage: Codable, Sendable, Hashable, Identifiable {
    public var id: String { bundlePath ?? "process:" + name }
    public var name: String
    public var bundleID: String?
    /// The app bundle (/Applications/Microsoft Word.app); nil for processes outside any app.
    public var bundlePath: String?
    public var category: AppCategory
    /// The memory Activity Monitor shows, summed over the app's processes.
    public var bytes: UInt64
    public var processCount: Int
    /// The app's main process (the one macOS knows as the running app), when it is one.
    public var mainPID: Int32?

    public init(name: String, bundleID: String?, bundlePath: String?, category: AppCategory, bytes: UInt64, processCount: Int, mainPID: Int32?) {
        self.name = name; self.bundleID = bundleID; self.bundlePath = bundlePath; self.category = category
        self.bytes = bytes; self.processCount = processCount; self.mainPID = mainPID
    }
}

/// Memory per app, read from the kernel for this user's processes (other users' and the system's
/// own processes are not readable, and are counted as what is left over).
public enum AppMemory {
    /// Every app and background process this user runs, biggest first, leaving out `excluding`
    /// and their child processes (the model engines, counted separately).
    /// `otherUsers` gives figures for processes this user cannot read (root's agents, WindowServer),
    /// from `otherUsersFootprints()`; without it they are left out.
    public static func snapshot(excluding roots: Set<Int32> = [], otherUsers: [Int32: UInt64] = [:]) -> [AppUsage] {
        let needed = proc_listallpids(nil, 0)
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(needed) + 64)
        let n = pids.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size)) }
        guard n > 0 else { return [] }
        let list = Array(pids.prefix(Int(n))).filter { $0 > 0 }
        let parents = Dictionary(uniqueKeysWithValues: list.map { ($0, parent($0)) })
        func underRoot(_ pid: Int32) -> Bool {
            var p = pid, hops = 0
            while p > 1, hops < 32 { if roots.contains(p) { return true }; p = parents[p] ?? 0; hops += 1 }
            return false
        }
        var groups: [String: AppUsage] = [:]
        for pid in list where !underRoot(pid) {
            guard let bytes = Processes.footprint(pid) ?? otherUsers[pid], bytes > 0, let path = executablePath(pid) else { continue }
            if let bundle = outerBundle(of: path) {
                var g = groups[bundle] ?? {
                    let info = Bundle(path: bundle)?.infoDictionary
                    let id = info?["CFBundleIdentifier"] as? String
                    let name = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
                        ?? ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
                    return AppUsage(name: name, bundleID: id, bundlePath: bundle,
                                    category: category(bundleID: id, declared: info?["LSApplicationCategoryType"] as? String, path: bundle),
                                    bytes: 0, processCount: 0, mainPID: nil)
                }()
                g.bytes += bytes; g.processCount += 1
                // The main process lives directly in the bundle's Contents/MacOS (helpers sit deeper).
                let main = bundle + "/Contents/MacOS/"
                if g.mainPID == nil, path.hasPrefix(main), !path.dropFirst(main.count).contains("/") { g.mainPID = pid }
                groups[bundle] = g
            } else {
                let name = (path as NSString).lastPathComponent
                var g = groups["process:" + name] ?? AppUsage(name: name, bundleID: nil, bundlePath: nil, category: .background,
                                                               bytes: 0, processCount: 0, mainPID: nil)
                g.bytes += bytes; g.processCount += 1
                groups["process:" + name] = g
            }
        }
        // A stray process named like an app (an updater or shim run from outside the bundle) joins that app.
        for (key, g) in groups where g.bundlePath == nil {
            if let target = groups.first(where: { $0.value.bundlePath != nil && $0.value.name == g.name })?.key {
                groups[target]?.bytes += g.bytes; groups[target]?.processCount += g.processCount
                groups[key] = nil
            }
        }
        return groups.values.sorted { $0.bytes > $1.bytes }
    }

    /// The memory of other users' processes (root's agents, WindowServer…), which this user cannot
    /// read: from `top`, which runs as root and reports the same footprint Activity Monitor shows.
    /// Only the biggest are asked for; the rest are small. About half a second, so call it sparingly.
    public static func otherUsersFootprints(limit: Int = 40) -> [Int32: UInt64] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        p.arguments = ["-l", "1", "-stats", "pid,mem", "-o", "mem", "-n", String(limit)]
        let out = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [:] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return [:] }
        return parseTop(String(decoding: data, as: UTF8.self))
    }

    /// `top -stats pid,mem` rows ("543    2334M", "417  1621M+") as pid → bytes.
    public static func parseTop(_ text: String) -> [Int32: UInt64] {
        var out: [Int32: UInt64] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count >= 2, let pid = Int32(f[0]) else { continue }
            var v = String(f[1]).trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
            guard let unit = v.last else { continue }
            let scale: Double
            switch unit {
            case "B": scale = 1
            case "K": scale = 1024
            case "M": scale = 1_048_576
            case "G": scale = 1_073_741_824
            case "T": scale = 1_099_511_627_776
            default: continue
            }
            v.removeLast()
            guard let n = Double(v) else { continue }
            out[pid] = UInt64(n * scale)
        }
        return out
    }

    /// The biggest processes outside any app (agents, daemons, WindowServer), to name them.
    public static func biggestBackground(_ apps: [AppUsage], limit: Int = 3) -> [AppUsage] {
        Array(apps.filter { $0.category == .background }.sorted { $0.bytes > $1.bytes }.prefix(limit))
    }

    /// Totals per category, biggest first.
    public static func byCategory(_ apps: [AppUsage]) -> [(AppCategory, UInt64)] {
        var sums: [AppCategory: UInt64] = [:]
        for a in apps { sums[a.category, default: 0] += a.bytes }
        return sums.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    /// The outermost .app bundle a path lies in (helpers inside Chrome.app count as Chrome).
    public static func outerBundle(of path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<r.lowerBound]) + ".app"
        // Apps inside system folders that are really parts of macOS (loginwindow, Dock…) stay in background.
        if bundle.hasPrefix("/System/Library/CoreServices/") || bundle.hasPrefix("/System/Library/PrivateFrameworks/")
            || bundle.hasPrefix("/System/Library/Frameworks/") || bundle.hasPrefix("/usr/") || bundle.hasPrefix("/Library/Apple/") {
            return nil
        }
        return bundle
    }

    /// Well-known apps by bundle id first, then the category the app declares in its Info.plist.
    public static func category(bundleID: String?, declared: String?, path: String) -> AppCategory {
        let id = (bundleID ?? "").lowercased()
        let browsers = ["com.google.chrome", "com.apple.safari", "org.mozilla.firefox", "company.thebrowser.browser", "com.microsoft.edgemac",
                        "com.brave.browser", "com.operasoftware.opera", "com.vivaldi.vivaldi", "app.zen-browser.zen", "com.kagi.kagimacos"]
        if browsers.contains(where: { id.hasPrefix($0) }) { return .browsers }
        let office = ["com.microsoft.word", "com.microsoft.excel", "com.microsoft.powerpoint", "com.microsoft.outlook", "com.microsoft.onenote",
                      "com.apple.iwork.", "com.apple.mail", "com.apple.notes", "com.apple.preview", "com.adobe.acrobat", "notion.id", "md.obsidian"]
        if office.contains(where: { id.hasPrefix($0) }) { return .office }
        let talk = ["com.tinyspeck.slackmacgap", "com.microsoft.teams", "us.zoom.xos", "com.hnc.discord", "com.apple.mobilesms",
                    "net.whatsapp", "ru.keepcoder.telegram", "org.whispersystems.signal-desktop", "com.apple.facetime", "com.webex."]
        if talk.contains(where: { id.hasPrefix($0) }) { return .communication }
        switch declared ?? "" {
        case "public.app-category.productivity", "public.app-category.business", "public.app-category.education", "public.app-category.reference":
            return .office
        case "public.app-category.social-networking":
            return .communication
        case "public.app-category.graphics-design", "public.app-category.photography", "public.app-category.video", "public.app-category.music",
             "public.app-category.entertainment":
            return .creative
        case "public.app-category.developer-tools":
            return .developer
        default:
            return path.hasPrefix("/System/") ? .background : .other
        }
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func parent(_ pid: Int32) -> Int32 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? Int32(info.pbi_ppid) : 0
    }
}

/// Which running apps to suggest quitting to make room, and how much that would free.
public enum QuitAdvice {
    public struct Candidate: Sendable, Hashable {
        public var app: AppUsage
        /// When the person last switched to it (nil: not since Ghost State started watching).
        public var lastActive: Date?
        public init(app: AppUsage, lastActive: Date?) { self.app = app; self.lastActive = lastActive }
    }

    /// How much of an app's Activity Monitor figure comes back when it quits. That figure includes
    /// memory macOS has compressed or swapped out, so the apps' figures add up to more than is in use:
    /// scale them to what is (in use, less what the system holds), and never count more than 85%.
    public static func reclaimShare(memory: MemoryInfo, apps: [AppUsage]) -> Double {
        let counted = Double(apps.reduce(UInt64(0)) { $0 + $1.bytes })
        let inUse = Double(memory.totalBytes) - Double(memory.availableBytes) - Double(memory.wiredBytes)
        guard counted > 0, inUse > 0 else { return 0.5 }
        return min(0.85, max(0.25, inUse / counted))
    }
    public static func reclaimable(_ app: AppUsage, share: Double) -> UInt64 { UInt64(Double(app.bytes) * share) }

    /// Big apps the person is not using right now, biggest first: never the app in front, one used in the
    /// last `recent` seconds, an app they asked to keep, or Ghost State. With `need`, just enough to cover it.
    public static func suggest(_ candidates: [Candidate], frontmost: String?, keep: Set<String>, need: UInt64? = nil, share: Double = 0.6,
                               minimum: UInt64 = 300 << 20, recent: TimeInterval = 300, now: Date = Date()) -> [AppUsage] {
        let eligible = candidates.filter { c in
            guard let id = c.app.bundleID, c.app.bytes >= minimum else { return false }
            if id == frontmost || keep.contains(id) || id.hasPrefix("app.ghoststate") { return false }
            if let last = c.lastActive, now.timeIntervalSince(last) < recent { return false }
            return true
        }
        .map(\.app).sorted { $0.bytes > $1.bytes }
        guard let need else { return Array(eligible.prefix(4)) }
        var chosen: [AppUsage] = [], freed: UInt64 = 0
        for a in eligible where freed < need { chosen.append(a); freed += reclaimable(a, share: share) }
        return chosen   // may fall short; callers say so
    }
}

extension QuitAdvice {
    /// What to free for the fit to fit with room to spare, when quitting apps could do it (nil
    /// when it already fits, or the model is too big for this Mac whatever is quit). Suggestions
    /// aim for this; what they say uses the plain shortfall (see `sentence`).
    public static func need(_ fit: FitEstimate, totalBytes: UInt64) -> UInt64? {
        guard fit.verdict != .fits, fit.overGPULimit != true, FitEstimate.macCanHold(fit.totalBytes, MemoryInfo(totalBytes: totalBytes, availableBytes: 0)) else { return nil }
        let gap = fit.shortOfRoomBytes
        return gap > 0 ? UInt64(gap) : nil
    }
    /// The figure an app's row shows in a quit suggestion: what quitting it frees, so the rows
    /// add up to the sentence above them. (Activity Monitor's figure, larger because it counts
    /// compressed memory, goes in the row's help.)
    public static func rowFigure(_ app: AppUsage, share: Double) -> UInt64 { reclaimable(app, share: share) }
    /// The sentence over a quit suggestion. Its gap is the one "Short by" shows; the room to spare
    /// is named as such, never folded into a second, larger "needed".
    public static func sentence(names: String, frees: UInt64, need: UInt64, fit: FitEstimate) -> String {
        let freed = "Quitting \(names) would free about \(ByteFormat.memory(frees))"
        let short = UInt64(max(0, fit.shortBytes))
        if frees >= need { return freed + ": enough to fit, with room to spare." }
        if frees >= short { return freed + ": enough to start it, without much room to spare." }
        return freed + " of the \(ByteFormat.memory(short)) it is short."
    }
}


extension MemoryInfo {
    /// Overview's "macOS and apps", in two: macOS itself (wired memory: the kernel, graphics and
    /// system extensions, which no app owns and nothing can quit) and apps. A running model's pinned
    /// weights are wired too but counted as the model, so they come off first.
    public func systemSplit(systemBytes: UInt64, modelWeightsBytes: UInt64) -> (macOS: UInt64, apps: UInt64) {
        let wired = wiredBytes > modelWeightsBytes ? wiredBytes - modelWeightsBytes : 0
        let macOS = min(wired, systemBytes)
        return (macOS, systemBytes - macOS)
    }
}
