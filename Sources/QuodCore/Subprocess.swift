import Foundation

/// Runs a command to its end. Its output goes through files, so a large one can't block it; cancelling the task stops it.
enum Subprocess {
    struct Output { var status: Int32; var out: Data; var err: Data; var timedOut: Bool; var stalled = false }

    /// `stall` is how many seconds it may wait for a program of its own while neither does anything, before it is stopped.
    static func run(_ executable: String, _ arguments: [String], environment: [String: String], directory: URL,
                    input: Data? = nil, timeout: TimeInterval, stall: Int? = nil) async throws -> Output {
        try Task.checkCancellation()
        let files = FileManager.default
        let box = files.temporaryDirectory.appending(path: "quod-io-\(UUID().uuidString)")
        try files.createDirectory(at: box, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: box) }
        let (inURL, outURL, errURL) = (box.appending(path: "in"), box.appending(path: "out"), box.appending(path: "err"))
        for url in [inURL, outURL, errURL] { files.createFile(atPath: url.path, contents: url == inURL ? input ?? Data() : nil) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = try FileHandle(forReadingFrom: inURL)
        process.standardOutput = try FileHandle(forWritingTo: outURL)
        process.standardError = try FileHandle(forWritingTo: errURL)

        let launch = Launch(process), expired = Flag(), stalled = Flag()
        let watchdog = Task {
            try await Task.sleep(for: .seconds(timeout))
            expired.set()
            launch.stop()
        }
        let watcher = stall.map { stall in
            Task {
                while launch.pid == nil { try await Task.sleep(for: .milliseconds(200)) }
                try await Stall.wait(for: launch.pid ?? 0, seconds: stall)
                stalled.set()
                launch.stop()
            }
        }
        defer {
            watchdog.cancel()
            watcher?.cancel()
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in done.resume() }
                do { try launch.start() } catch { process.terminationHandler = nil; done.resume(throwing: error) }
            }
        } onCancel: { launch.stop() }
        try Task.checkCancellation()
        return Output(status: process.terminationStatus, out: (try? Data(contentsOf: outURL)) ?? Data(),
                      err: (try? Data(contentsOf: errURL)) ?? Data(), timedOut: expired.isSet, stalled: stalled.isSet)
    }

    /// A process that is started and stopped from different threads. One stopped before it was started never starts.
    final class Launch: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var isStopped = false
        init(_ process: Process) { self.process = process }

        /// Its number, once it has started.
        var pid: pid_t? { lock.withLock { process.processIdentifier > 0 ? process.processIdentifier : nil } }

        func start() throws {
            try lock.withLock {
                if isStopped { throw CancellationError() }
                try process.run()
            }
        }

        func stop() {
            lock.withLock { isStopped = true }
            guard process.isRunning else { return }
            process.terminate()
            let (process, pid) = (process, process.processIdentifier)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(pid, SIGKILL) } }
        }
    }

    /// Taken once, by whichever of several things happens first.
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var isTaken = false
        func take() -> Bool { lock.withLock { defer { isTaken = true }; return !isTaken } }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    /// Notices when a process has locked up with one that it started: both are there, and neither uses the processor any more.
    enum Stall {
        /// Returns once that has been so for this many seconds in a row, and throws when the task is cancelled.
        static func wait(for pid: pid_t, seconds: Int) async throws {
            var (quiet, before) = (0, used(by: [pid] + children(of: pid)))
            while quiet < seconds {
                try await Task.sleep(for: .seconds(1))
                let started = children(of: pid)
                let now = used(by: [pid] + started)
                quiet = !started.isEmpty && now - before < 0.02 ? quiet + 1 : 0
                before = now
            }
        }

        static func children(of pid: pid_t) -> [pid_t] {
            var found = [pid_t](repeating: 0, count: 64)
            let count = proc_listchildpids(pid, &found, Int32(found.count * MemoryLayout<pid_t>.size))
            return found.prefix(max(0, Int(count))).filter { $0 > 0 }
        }

        /// The processor time they have used so far, in seconds.
        static func used(by pids: [pid_t]) -> Double {
            var clock = mach_timebase_info_data_t()
            mach_timebase_info(&clock)
            let ticks = pids.reduce(0.0) { sum, pid in
                var usage = rusage_info_v2()
                let status = withUnsafeMutablePointer(to: &usage) { pointer in
                    pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
                }
                return status == 0 ? sum + Double(usage.ri_user_time) + Double(usage.ri_system_time) : sum
            }
            return ticks * Double(clock.numer) / Double(clock.denom) / 1e9
        }
    }

    /// The few variables a command needs, with the places command line tools are installed on its path.
    static func environment(keeping extra: [String] = []) -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        var result = own.filter { (["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SHELL"] + extra).contains($0.key) }
        result["HOME"] = result["HOME"] ?? NSHomeDirectory()
        result["PATH"] = toolFolders.joined(separator: ":")
        return result
    }

    static var toolFolders: [String] { toolFolders(home: NSHomeDirectory()) }

    /// The usual places first, then those of the version managers and package managers for Node, which Codex is often installed with.
    /// A program found there needs the `node` beside it, so these folders are on the path of what is run too.
    static func toolFolders(home: String) -> [String] {
        let files = FileManager.default
        func versions(_ folder: String, _ bin: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(folder)/\($0)/\(bin)" }
        }
        let others = ["/.npm-global/bin", "/.volta/bin", "/.bun/bin", "/Library/pnpm", "/.asdf/shims", "/.local/share/mise/shims"].map { home + $0 }
            + versions(home + "/.nvm/versions/node", "bin") + versions(home + "/Library/Application Support/fnm/node-versions", "installation/bin")
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            + others.filter { files.fileExists(atPath: $0) }
    }

    /// What the engines run in. Without it nothing is run, since what the model wrote must not reach this Mac's files or the network.
    static let sandbox = "/usr/bin/sandbox-exec"
    static func sandboxProblem(_ path: String = sandbox) -> String? {
        FileManager.default.isExecutableFile(atPath: path) ? nil
            : "This version of macOS no longer has the tool that keeps the math engines away from your files, so Quod runs none. Look for a newer version of Quod."
    }

    static func find(_ tool: String) -> String? {
        toolFolders.map { $0 + "/" + tool }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Without Apple's developer tools, /usr/bin/python3 is a stand-in that only opens a window offering to install them.
    static var systemPythonIsReal: Bool { ["/Library/Developer/CommandLineTools/usr/bin/python3", "/var/db/xcode_select_link", "/Applications/Xcode.app"]
        .contains { FileManager.default.fileExists(atPath: $0) } }

    static func isUsablePython(_ path: String, systemIsReal: Bool = systemPythonIsReal) -> Bool {
        FileManager.default.isExecutableFile(atPath: path) && (path != "/usr/bin/python3" || systemIsReal)
    }
}
