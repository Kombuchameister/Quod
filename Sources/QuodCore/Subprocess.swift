import Foundation

/// Runs a command to its end. Its output goes through files, so a large one can't block it; cancelling the task stops it.
enum Subprocess {
    struct Output { var status: Int32; var out: Data; var err: Data; var timedOut: Bool }

    static func run(_ executable: String, _ arguments: [String], environment: [String: String], directory: URL,
                    input: Data? = nil, timeout: TimeInterval) async throws -> Output {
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

        let expired = Flag()
        let watchdog = Task {
            try await Task.sleep(for: .seconds(timeout))
            expired.set()
            stop(process)
        }
        defer { watchdog.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in done.resume() }
                do { try process.run() } catch { process.terminationHandler = nil; done.resume(throwing: error) }
            }
        } onCancel: { stop(process) }
        try Task.checkCancellation()
        return Output(status: process.terminationStatus, out: (try? Data(contentsOf: outURL)) ?? Data(),
                      err: (try? Data(contentsOf: errURL)) ?? Data(), timedOut: expired.isSet)
    }

    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(pid, SIGKILL) } }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    /// The few variables a command needs, with the places command line tools are installed on its path.
    static func environment(keeping extra: [String] = []) -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        var result = own.filter { (["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SHELL"] + extra).contains($0.key) }
        result["HOME"] = result["HOME"] ?? NSHomeDirectory()
        result["PATH"] = toolFolders.joined(separator: ":")
        return result
    }

    static let toolFolders = [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    static func find(_ tool: String) -> String? {
        toolFolders.map { $0 + "/" + tool }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
