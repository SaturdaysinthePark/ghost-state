import Foundation

/// A small set of real coding tasks, to compare models by whether their code works, not just by
/// speed. Each task asks for one Python function or class; the answer's code runs against tests in
/// a sandbox (no network, no writes outside a scratch folder, 15 seconds at most).
public enum CodingSuite {
    public struct Task: Sendable, Hashable {
        public var id: String
        public var title: String
        public var prompt: String
        public var tests: String
    }

    public struct Result: Codable, Sendable, Hashable {
        public var taskID: String
        public var title: String
        public var passed: Bool
        /// What went wrong, when it failed (the last lines of the test output).
        public var detail: String
        public var seconds: Double
        public var completionTokens: Int?
        /// The code it wrote, as it was run (results saved before this was kept have none).
        public var code: String?
    }

    public struct Summary: Codable, Sendable, Hashable {
        public var model: String
        public var results: [Result]
        public var passed: Int { results.filter(\.passed).count }
        public var seconds: Double { results.reduce(0) { $0 + $1.seconds } }
    }

    public static let tasks: [Task] = [
        Task(id: "fib", title: "Fibonacci", prompt: "Write a Python function `fib(n: int) -> int` returning the n-th Fibonacci number (fib(0) = 0, fib(1) = 1), iteratively, fast for n up to 10000.",
             tests: "assert fib(0) == 0\nassert fib(1) == 1\nassert fib(10) == 55\nassert fib(90) == 2880067194370816120\nassert len(str(fib(10000))) == 2090"),
        Task(id: "palindrome", title: "Palindromes", prompt: "Write a Python function `is_palindrome(s: str) -> bool` that ignores case and every character that is not a letter or digit.",
             tests: "assert is_palindrome('A man, a plan, a canal: Panama')\nassert not is_palindrome('race a car')\nassert is_palindrome('')\nassert is_palindrome('No lemon, no melon')\nassert not is_palindrome('ab')"),
        Task(id: "intervals", title: "Merge intervals", prompt: "Write a Python function `merge(intervals: list[list[int]]) -> list[list[int]]` that merges overlapping (or touching) closed intervals and returns them sorted by start.",
             tests: "assert merge([[1,3],[2,6],[8,10],[15,18]]) == [[1,6],[8,10],[15,18]]\nassert merge([[1,4],[4,5]]) == [[1,5]]\nassert merge([]) == []\nassert merge([[5,7],[1,2]]) == [[1,2],[5,7]]\nassert merge([[1,10],[2,3],[4,5]]) == [[1,10]]"),
        Task(id: "roman", title: "Roman numerals", prompt: "Write a Python function `roman_to_int(s: str) -> int` converting a Roman numeral (I, V, X, L, C, D, M, with subtractive pairs) to an integer.",
             tests: "assert roman_to_int('III') == 3\nassert roman_to_int('LVIII') == 58\nassert roman_to_int('MCMXCIV') == 1994\nassert roman_to_int('IV') == 4\nassert roman_to_int('MMMCMXCIX') == 3999"),
        Task(id: "brackets", title: "Balanced brackets", prompt: "Write a Python function `balanced(s: str) -> bool` that says whether every (), [] and {} in s is properly closed and nested; other characters are ignored.",
             tests: "assert balanced('()[]{}')\nassert not balanced('(]')\nassert balanced('{[()()]}')\nassert not balanced('((')\nassert balanced('a(b)c')\nassert not balanced(')(')"),
        Task(id: "flatten", title: "Flatten", prompt: "Write a Python function `flatten(items: list) -> list` that flattens arbitrarily nested lists (and tuples) into one list, keeping strings whole.",
             tests: "assert flatten([1,[2,[3,[4]]],5]) == [1,2,3,4,5]\nassert flatten([]) == []\nassert flatten(['ab',('c',['d'])]) == ['ab','c','d']\nassert flatten([[[]]]) == []"),
        Task(id: "topk", title: "Top words", prompt: "Write a Python function `top_words(text: str, k: int) -> list[str]` returning the k most frequent words (case-insensitive, letters and apostrophes only), ties broken alphabetically.",
             tests: "assert top_words('the cat and the hat and the bat', 2) == ['the','and']\nassert top_words('B a b A c', 3) == ['a','b','c']\nassert top_words('', 3) == []\nassert top_words(\"Don't stop, don't\", 1) == [\"don't\"]"),
        Task(id: "lru", title: "LRU cache", prompt: "Write a Python class `LRUCache` with `__init__(self, capacity: int)`, `get(self, key) -> int` (returning -1 when missing) and `put(self, key, value)`, evicting the least recently used key when full.",
             tests: "c = LRUCache(2)\nc.put(1, 1); c.put(2, 2)\nassert c.get(1) == 1\nc.put(3, 3)\nassert c.get(2) == -1\nc.put(4, 4)\nassert c.get(1) == -1\nassert c.get(3) == 3\nassert c.get(4) == 4\nc.put(3, 30)\nassert c.get(3) == 30"),
    ]

    static let instructions = "Reply with one ```python code block holding the complete code and nothing else: no explanation, no example usage, no tests."

    /// The first fenced code block (preferring python), or the whole answer when there is none.
    public static func code(in answer: String) -> String {
        // Thinking models may wrap reasoning (and draft code) in <think>…</think>; never run that.
        let answer = answer.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        var blocks: [(String, String)] = []
        var lang = "", lines: [Substring] = [], inside = false
        for line in answer.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if inside { blocks.append((lang, lines.joined(separator: "\n"))); lines = []; inside = false }
                else { lang = String(t.dropFirst(3)).lowercased(); inside = true }
            } else if inside { lines.append(line) }
        }
        if inside, !lines.isEmpty { blocks.append((lang, lines.joined(separator: "\n"))) }
        let chosen = (blocks.first { $0.0.hasPrefix("py") } ?? blocks.first)?.1 ?? answer
        return chosen.trimmingCharacters(in: .newlines)
    }

    /// Runs `code` followed by `tests` in a sandbox. Returns whether every assertion held, and the output.
    /// The real Python interpreter (not the /usr/bin/python3 shim, which needs to write caches that
    /// the sandbox forbids).
    static func realPython() async -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3"] + path.split(separator: ":").map { $0 + "/python3" } + ["/usr/bin/python3"]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            if let r = try? await Exec.run(c, ["-c", "import sys; print(sys.executable)"], timeout: 30), r.code == 0 {
                let exe = r.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last.map(String.init) ?? ""
                if FileManager.default.isExecutableFile(atPath: exe) { return exe }
            }
        }
        return nil
    }

    public static func check(code: String, tests: String, python: String? = nil) async -> (Bool, String) {
        var interpreter = python
        if interpreter == nil { interpreter = await realPython() }
        guard let python = interpreter else { return (false, "Python 3 is not installed.") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ghoststate-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try (code + "\n\n" + tests + "\nprint('ALL PASSED')\n").write(to: dir.appendingPathComponent("check.py"), atomically: true, encoding: .utf8)
        } catch { return (false, error.localizedDescription) }
        let real = (dir.path as NSString).resolvingSymlinksInPath
        let profile = """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (subpath "\(real)") (literal "/dev/null"))
        """
        var exe = python, args = ["-I", "-B", dir.appendingPathComponent("check.py").path]
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") {
            args = ["-p", profile, python] + args
            exe = "/usr/bin/sandbox-exec"
        }
        let began = Date()
        do {
            let r = try await Exec.run(exe, args, timeout: 15, environment: ["PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": real + "/"])
            if Date().timeIntervalSince(began) >= 14.5 { return (false, "Did not finish in 15 seconds") }
            let ok = r.code == 0 && r.output.contains("ALL PASSED")
            let tail = r.output.split(separator: "\n").suffix(3).joined(separator: "\n")
            return (ok, ok ? "" : (tail.isEmpty ? "exit \(r.code)" : tail))
        } catch {
            return (false, "Did not finish in 15 seconds")
        }
    }

    /// Asks `model` (through the router) to solve each task, and checks each answer.
    public static func run(model: String, port: Int = ModelRouter.defaultPort, tasks: [Task] = tasks,
                           progress: @escaping @Sendable (Result) -> Void = { _ in }) async -> Summary {
        var results: [Result] = []
        for task in tasks {
            if _Concurrency.Task.isCancelled { break }
            let started = Date()
            var answer = "", tokens: Int?
            do {
                for try await e in RouterChat.stream(model: model, messages: [.init(role: "user", content: task.prompt + "\n\n" + instructions)],
                                                     maxTokens: 4096, temperature: 0, port: port, client: "Ghost State Tests") {
                    if case .text(let t) = e { answer += t }
                    if case .done(let s) = e { tokens = s.completionTokens }
                }
            } catch {
                let r = Result(taskID: task.id, title: task.title, passed: false, detail: error.localizedDescription,
                               seconds: Date().timeIntervalSince(started), completionTokens: nil)
                results.append(r); progress(r); continue
            }
            let seconds = Date().timeIntervalSince(started)
            let written = code(in: answer)
            let (ok, detail) = await check(code: written, tests: task.tests)
            let r = Result(taskID: task.id, title: task.title, passed: ok, detail: detail, seconds: seconds, completionTokens: tokens, code: written)
            results.append(r)
            progress(r)
        }
        return Summary(model: model, results: results)
    }
}
