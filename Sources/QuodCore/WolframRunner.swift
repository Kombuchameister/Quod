import Foundation

/// Runs Wolfram Language on a kernel on this Mac: each script in a kernel of its own, in a sandbox without network or files.
public struct WolframRunner: Sendable {
    public struct Answer: Sendable { public var text: String; public var version: String; public var kernel: String; public var seconds: Double }

    public static let kernelKey = "wolfram.kernel"
    static let workingKey = "wolfram.kernel.working"

    /// Kernels to try, the one set in Settings first, then the one that worked last.
    public static var kernels: [String] {
        let defaults = UserDefaults.standard
        let inside = "/Contents/MacOS/WolframKernel"
        let standard = ["/Applications/Wolfram Engine.app", "/Applications/Wolfram.app", "/Applications/Mathematica.app"].map { $0 + inside }
        var seen = Set<String>()
        return ([defaults.string(forKey: kernelKey), defaults.string(forKey: workingKey)].compactMap { $0 } + standard)
            .filter { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) && seen.insert($0).inserted }
    }

    let timeLimit: Int
    let useWarmWorker: Bool
    public init(timeLimit: Int = 90, useWarmWorker: Bool = true) {
        self.timeLimit = timeLimit
        self.useWarmWorker = useWarmWorker
    }

    public static func shutdownWarmWorkers() {
        Task { await WarmWolframPool.shared.shutdown() }
    }

    static func resource(_ name: String) throws -> URL {
        // In the app, the resources sit in Contents/Resources; from the command line, in the package's bundle.
        if let url = Bundle.main.resourceURL?.appending(path: name), FileManager.default.fileExists(atPath: url.path) { return url }
        guard let url = Bundle.module.url(forResource: name, withExtension: nil) else { throw QuodError("Quod's file \(name) is missing.") }
        return url
    }

    public func run(_ code: String) async throws -> Answer {
        let kernels = Self.kernels
        guard !kernels.isEmpty else {
            throw QuodError("No Wolfram kernel found. Install Wolfram, or choose another engine in Settings → Math Engine.")
        }
        // A licence allows only so many kernels at once, and a refusal then reads like an expired one. So wait and try again.
        // One that never worked here most likely isn't activated, and gets no second try.
        let attempts = UserDefaults.standard.string(forKey: Self.workingKey).map(kernels.contains) == true ? 6 : 1
        for attempt in 0..<attempts {
            if attempt > 0 { try await Task.sleep(for: .seconds(3)) }
            var refusals: [String] = []
            for kernel in kernels {
                do {
                    let answer = try await run(code, on: kernel)
                    UserDefaults.standard.set(kernel, forKey: Self.workingKey)
                    return answer
                } catch let refusal as KernelRefused {
                    refusals.append("\(Self.name(kernel)): \(refusal.reason)")
                }
            }
            if attempt == attempts - 1 { throw QuodError("Wolfram did not start. " + refusals.joined(separator: "\n")) }
        }
        throw CancellationError()
    }

    /// Whether a kernel runs here: its version, or else why not.
    public static func test(_ kernel: String) async -> (version: String?, problem: String) {
        do { return (try await WolframRunner(timeLimit: 30, useWarmWorker: false).run("\"ok\"", on: kernel).version.split(separator: " ").first.map(String.init) ?? "", "") }
        catch { return (nil, (error as? KernelRefused)?.reason ?? error.localizedDescription) }
    }

    /// Why no kernel can be used, or nil when one can. A kernel that has worked here before is trusted, since starting one takes
    /// seconds. One that never has is tried: the free engine is often installed but not activated.
    static func unusable() async -> String? {
        let kernels = Self.kernels
        if kernels.isEmpty { return "No Wolfram kernel was found. Install Wolfram, or choose another engine in Settings → Math Engine." }
        if let worked = UserDefaults.standard.string(forKey: workingKey), kernels.contains(worked) { return nil }
        var refusals: [String] = []
        for kernel in kernels {
            let (version, problem) = await test(kernel)
            if version != nil {
                UserDefaults.standard.set(kernel, forKey: workingKey)
                return nil
            }
            refusals.append("\(name(kernel)): \(problem)")
        }
        return "Wolfram did not start. " + refusals.joined(separator: "\n")
    }

    /// Gets the kernel that the next job will use ready for it. Only one that has worked here: another may ask for a licence.
    static func prepare(_ name: String, code: String) async {
        guard let kernel = kernels.first, kernel == UserDefaults.standard.string(forKey: workingKey) else { return }
        await WarmWolframPool.shared.prepare(name, code: code, on: kernel)
    }

    struct KernelRefused: Error { var reason: String }

    /// The kernel and the program that draws for it wait for each other. This happens now and then inside Wolfram 15.0, whose kernel
    /// then waits for a lock of its own, so that its time limit does not end it either. Nothing is wrong with the code.
    struct Stalled: Error {}
    /// How many seconds both may do nothing before that is taken to have happened. A picture takes a few, and keeps one of them busy.
    static let stallTime = 10

    /// Runs a job once more, on a new kernel, if the first one locked up.
    static func despiteStalls<T>(_ job: () async throws -> T) async throws -> T {
        do { return try await job() } catch is Stalled {}
        try Task.checkCancellation()
        do { return try await job() } catch is Stalled {
            throw QuodError("Wolfram stopped responding while it drew, twice in a row. Try again, or choose SymPy in Settings → Math Engine.")
        }
    }

    public static func name(_ kernel: String) -> String {
        kernel.split(separator: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) } ?? kernel
    }

    private func run(_ code: String, on kernel: String) async throws -> Answer {
        if useWarmWorker {
            // The warm kernel takes one job at a time. One that would wait gets a kernel of its own, where the licence allows
            // a second, so that a long check doesn't hold up a plot.
            if await WarmWolframPool.shared.isWorking {
                do { return try await Self.despiteStalls { try await runOneShot(code, on: kernel) } } catch is KernelRefused {}
            }
            return try await WarmWolframPool.shared.run(code: code, on: kernel, timeLimit: timeLimit)
        }
        return try await Self.despiteStalls { try await runOneShot(code, on: kernel) }
    }

    private func runOneShot(_ code: String, on kernel: String) async throws -> Answer {
        let files = FileManager.default
        let made = files.temporaryDirectory.appending(path: "quod-wolfram-\(UUID().uuidString)")
        try files.createDirectory(at: made, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: made) }
        // The sandbox goes by real paths, and the temporary folder is reached through a link.
        guard let real = realpath(made.path, nil) else { throw QuodError("Could not make a folder for Wolfram.") }
        let work = String(cString: real)
        free(real)
        try JSONValue.object(["code": .string(code)]).data().write(to: URL(fileURLWithPath: work + "/req.json"))

        let worker = try Self.resource("worker.wl").resolvingSymlinksInPath()
        var environment = Subprocess.environment()
        environment["QUOD_WOLFRAM_REQ"] = work + "/req.json"
        environment["QUOD_WOLFRAM_RES"] = work + "/res.json"
        environment["QUOD_WOLFRAM_TIME_LIMIT"] = String(timeLimit)
        environment["QUOD_WOLFRAM_MEMORY_LIMIT"] = "2000000000"
        environment["TMPDIR"] = work
        let output = try await Subprocess.run(Subprocess.sandbox, [
            "-f", try Self.resource("sandbox.sb").path, "-D", "HOME=" + NSHomeDirectory(),
            "-D", "HOST=" + worker.deletingLastPathComponent().path, "-D", "WORK_DIR=" + work,
            kernel, "-noprompt", "-script", worker.path,
        ], environment: environment, directory: URL(fileURLWithPath: work), timeout: TimeInterval(timeLimit) + 15, stall: Self.stallTime)
        if output.stalled { throw Stalled() }
        if output.timedOut { throw QuodError("Wolfram ran past \(timeLimit) seconds and was stopped.") }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: work + "/res.json")), !data.isEmpty else {
            let said = String(decoding: output.out + output.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if said.contains("license") {
                throw KernelRefused(reason: "its licence was refused. It may have expired, or too many kernels may be open.")
            }
            throw KernelRefused(reason: said.isEmpty ? "it stopped without an answer, which usually means it is not activated." : String(said.prefix(200)))
        }
        let answer = try JSONValue.parse(data)
        guard answer["ok"]?.boolValue == true, let text = answer["text"]?.stringValue else {
            throw WolframRefusal(message: answer["error"]?.stringValue ?? "Wolfram gave no answer.")
        }
        return Answer(text: text, version: answer["version"]?.stringValue ?? "", kernel: kernel, seconds: answer["seconds"]?.doubleValue ?? 0)
    }
}

/// The code itself was refused: it doesn't parse or uses something that isn't allowed, so better code may work.
public struct WolframRefusal: LocalizedError, Sendable {
    public let message: String
    /// Refused by SymPy, which reads only part of the language: the code itself may be sound.
    public var fromSymPy = false
    public var errorDescription: String? { message }

    /// How the model is asked to write its answer again.
    var correction: String {
        fromSymPy
            ? "Write it so that it can be read: the check runs in SymPy, which reads only part of the Wolfram Language. Change only how an expression is written, never what it says. Where a part can't be written another way with the same meaning, leave it as printed."
            : "Give it again with the Wolfram Language corrected. Change only its syntax; keep what the selection says as printed."
    }
}

/// Maintains a single warm sandboxed Wolfram kernel worker per app to avoid cold-start overhead.
/// Automatically shuts down after `idleTimeout` seconds of inactivity and cleanly respawns on crash/timeout/cancel.
public actor WarmWolframPool {
    public static let shared = WarmWolframPool(idleTimeout: 300)

    private let idleTimeout: TimeInterval
    /// How long after the time limit, which the worker keeps itself, it is given up.
    private let grace: TimeInterval
    private let stallTime: Int

    private final class LineReader: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var waiters: [CheckedContinuation<String?, Never>] = []
        private var queuedLines: [String] = []
        private var isEOF = false

        func feed(_ data: Data) {
            if data.isEmpty {
                finish()
                return
            }
            var toResume: [(CheckedContinuation<String?, Never>, String)] = []
            lock.withLock {
                buffer.append(data)
                while let newlineRange = buffer.firstRange(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: 0..<newlineRange.lowerBound)
                    buffer.removeSubrange(0..<newlineRange.upperBound)
                    let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    if !waiters.isEmpty {
                        let waiter = waiters.removeFirst()
                        toResume.append((waiter, line))
                    } else {
                        queuedLines.append(line)
                    }
                }
            }
            for (waiter, line) in toResume { waiter.resume(returning: line) }
        }

        func finish() {
            var remainingWaiters: [CheckedContinuation<String?, Never>] = []
            var trailing: String?
            lock.withLock {
                if isEOF { return }
                isEOF = true
                if !buffer.isEmpty {
                    let line = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    buffer.removeAll()
                    if !waiters.isEmpty {
                        trailing = line
                    } else {
                        queuedLines.append(line)
                    }
                }
                remainingWaiters = waiters
                waiters.removeAll()
            }
            if let trailing, !remainingWaiters.isEmpty {
                let first = remainingWaiters.removeFirst()
                first.resume(returning: trailing)
            }
            for waiter in remainingWaiters { waiter.resume(returning: nil) }
        }

        func nextLine() async -> String? {
            await withCheckedContinuation { continuation in
                var immediate: String??
                lock.withLock {
                    if !queuedLines.isEmpty {
                        immediate = .some(queuedLines.removeFirst())
                    } else if isEOF {
                        immediate = .some(nil)
                    } else {
                        waiters.append(continuation)
                    }
                }
                if let immediate { continuation.resume(returning: immediate) }
            }
        }
    }

    private final class ErrorCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.withLock {
                data.append(chunk)
                if data.count > 8192 { data = data.suffix(8192) }
            }
        }
        var text: String {
            lock.withLock { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    private final class WorkerSession {
        let kernel: String
        let process: Process
        let workDir: String
        let stdinHandle: FileHandle
        let stdoutHandle: FileHandle
        let stderrHandle: FileHandle
        let lines: LineReader
        let stderr: ErrorCollector
        var counter: Int = 0
        /// What `prepare` has already loaded into it.
        var prepared: Set<String> = []

        init(kernel: String, process: Process, workDir: String, stdinHandle: FileHandle, stdoutHandle: FileHandle, stderrHandle: FileHandle, lines: LineReader, stderr: ErrorCollector) {
            self.kernel = kernel
            self.process = process
            self.workDir = workDir
            self.stdinHandle = stdinHandle
            self.stdoutHandle = stdoutHandle
            self.stderrHandle = stderrHandle
            self.lines = lines
            self.stderr = stderr
        }

        var isAlive: Bool { process.isRunning }

        func stop() {
            stdoutHandle.readabilityHandler = nil
            stderrHandle.readabilityHandler = nil
            if process.isRunning {
                try? stdinHandle.write(contentsOf: Data("QUIT\n".utf8))
                try? stdinHandle.close()
                let pid = process.processIdentifier
                let proc = process
                proc.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                    if proc.isRunning { kill(pid, SIGKILL) }
                }
            } else {
                try? stdinHandle.close()
            }
            lines.finish()
            try? stdoutHandle.close()
            try? stderrHandle.close()
            try? FileManager.default.removeItem(atPath: workDir)
        }
    }

    private var session: WorkerSession?
    private var isBusy = false
    private var isPreparing = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var idleTask: Task<Void, Never>?

    init(idleTimeout: TimeInterval = 300, grace: TimeInterval = 15, stallTime: Int = WolframRunner.stallTime) {
        self.idleTimeout = max(0.5, idleTimeout)
        self.grace = grace
        self.stallTime = stallTime
    }

    public var isRunning: Bool {
        session?.isAlive == true
    }

    var processID: pid_t? { session?.process.processIdentifier }

    /// Whether a job that came now would have to wait for another job. Waiting for what `prepare` began is quicker than starting anew.
    var isWorking: Bool { isBusy && (!isPreparing || !queue.isEmpty) }

    /// Starts the kernel and runs `code` on it while something else is waited for, so that the job to come finds it loaded. It stops
    /// when nothing comes, as after any job.
    func prepare(_ name: String, code: String, on kernel: String) async {
        guard !isBusy else { return }
        (isBusy, isPreparing) = (true, true)
        defer {
            isPreparing = false
            finish()
        }
        idleTask?.cancel()
        idleTask = nil
        if let session, session.kernel == kernel, session.isAlive, session.prepared.contains(name) { return }
        if (try? await perform(code: code, on: kernel, timeLimit: 30)) != nil { session?.prepared.insert(name) }
    }

    public func shutdown() {
        idleTask?.cancel()
        idleTask = nil
        if let current = session {
            session = nil
            current.stop()
        }
    }

    private func acquire() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            queue.append(continuation)
        }
    }

    private func release() {
        if !queue.isEmpty {
            let next = queue.removeFirst()
            next.resume()
        } else {
            isBusy = false
        }
    }

    /// However a job ended, a worker that is still there stops once nothing more comes.
    private func finish() {
        if session != nil { scheduleIdleShutdown() }
        release()
    }

    private func scheduleIdleShutdown() {
        idleTask?.cancel()
        let timeout = idleTimeout
        idleTask = Task {
            try? await Task.sleep(for: .seconds(timeout))
            if Task.isCancelled { return }
            self.shutdownIfIdle()
        }
    }

    private func shutdownIfIdle() {
        guard !isBusy else { return }
        shutdown()
    }

    func run(code: String, on kernel: String, timeLimit: Int) async throws -> WolframRunner.Answer {
        await acquire()
        defer { finish() }
        try Task.checkCancellation()
        idleTask?.cancel()
        idleTask = nil
        return try await WolframRunner.despiteStalls { try await perform(code: code, on: kernel, timeLimit: timeLimit) }
    }

    private func perform(code: String, on kernel: String, timeLimit: Int) async throws -> WolframRunner.Answer {
        let worker = try await ensureSession(for: kernel)
        worker.counter += 1
        let requestID = worker.counter
        let reqPath = "\(worker.workDir)/req-\(requestID).json"
        let resPath = "\(worker.workDir)/res-\(requestID).json"
        defer {
            if FileManager.default.fileExists(atPath: reqPath) {
                try? FileManager.default.removeItem(atPath: reqPath)
            }
            if FileManager.default.fileExists(atPath: resPath) {
                try? FileManager.default.removeItem(atPath: resPath)
            }
        }

        try JSONValue.object(["code": .string(code)]).data().write(to: URL(fileURLWithPath: reqPath))
        let command = try JSONValue.object([
            "id": .string(String(requestID)),
            "req": .string(reqPath),
            "res": .string(resPath),
            "timeLimit": .number(Double(timeLimit)),
        ]).data() + Data("\n".utf8)

        do {
            try worker.stdinHandle.write(contentsOf: command)
        } catch {
            let reason = worker.stderr.text
            shutdown()
            throw WolframRunner.KernelRefused(reason: reason.isEmpty ? "the warm kernel stopped unexpectedly." : String(reason.prefix(200)))
        }

        let expected = "QUOD_DONE \(requestID)"
        let doneLine: String?
        do {
            doneLine = try await waitForLine(matching: expected, in: worker, timeout: TimeInterval(timeLimit) + grace)
        } catch {
            shutdown()
            throw error
        }

        guard doneLine != nil else {
            let reason = worker.stderr.text
            shutdown()
            if reason.contains("license") {
                throw WolframRunner.KernelRefused(reason: "its licence was refused. It may have expired, or too many kernels may be open.")
            }
            throw WolframRunner.KernelRefused(reason: reason.isEmpty ? "the warm kernel stopped without an answer." : String(reason.prefix(200)))
        }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: resPath)), !data.isEmpty else {
            let reason = worker.stderr.text
            shutdown()
            throw WolframRunner.KernelRefused(reason: reason.isEmpty ? "it stopped without an answer, which usually means it is not activated." : String(reason.prefix(200)))
        }

        let answer = try JSONValue.parse(data)
        guard answer["ok"]?.boolValue == true, let text = answer["text"]?.stringValue else {
            throw WolframRefusal(message: answer["error"]?.stringValue ?? "Wolfram gave no answer.")
        }
        return WolframRunner.Answer(
            text: text,
            version: answer["version"]?.stringValue ?? "",
            kernel: kernel,
            seconds: answer["seconds"]?.doubleValue ?? 0
        )
    }

    private func ensureSession(for kernel: String) async throws -> WorkerSession {
        if let existing = session, existing.kernel == kernel, existing.isAlive {
            return existing
        }
        shutdown()

        let files = FileManager.default
        let made = files.temporaryDirectory.appending(path: "quod-wolfram-warm-\(UUID().uuidString)")
        try files.createDirectory(at: made, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let real = realpath(made.path, nil) else {
            try? files.removeItem(at: made)
            throw QuodError("Could not make a folder for Wolfram.")
        }
        let work = String(cString: real)
        free(real)

        let workerScript: URL
        let sandboxProfile: URL
        do {
            workerScript = try WolframRunner.resource("worker.wl").resolvingSymlinksInPath()
            sandboxProfile = try WolframRunner.resource("sandbox.sb")
        } catch {
            try? files.removeItem(atPath: work)
            throw error
        }

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let lines = LineReader()
        let stderr = ErrorCollector()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            lines.feed(handle.availableData)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                stderr.append(chunk)
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: Subprocess.sandbox)
        process.arguments = [
            "-f", sandboxProfile.path,
            "-D", "HOME=" + NSHomeDirectory(),
            "-D", "HOST=" + workerScript.deletingLastPathComponent().path,
            "-D", "WORK_DIR=" + work,
            kernel, "-noprompt", "-script", workerScript.path,
        ]
        var env = Subprocess.environment()
        env["QUOD_WOLFRAM_DAEMON"] = "1"
        env["QUOD_WOLFRAM_TIME_LIMIT"] = "90"
        env["QUOD_WOLFRAM_MEMORY_LIMIT"] = "2000000000"
        env["TMPDIR"] = work
        process.environment = env
        process.currentDirectoryURL = URL(fileURLWithPath: work)
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.terminationHandler = { _ in lines.finish() }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            try? files.removeItem(atPath: work)
            throw WolframRunner.KernelRefused(reason: error.localizedDescription)
        }

        let created = WorkerSession(
            kernel: kernel,
            process: process,
            workDir: work,
            stdinHandle: stdinPipe.fileHandleForWriting,
            stdoutHandle: stdoutPipe.fileHandleForReading,
            stderrHandle: stderrPipe.fileHandleForReading,
            lines: lines,
            stderr: stderr
        )
        session = created

        let readyLine: String?
        do {
            readyLine = try await waitForLine(matching: "QUOD_READY", in: created, timeout: 25)
        } catch {
            shutdown()
            throw WolframRunner.KernelRefused(reason: "it took too long to start.")
        }

        guard readyLine != nil else {
            let reason = stderr.text
            shutdown()
            if reason.contains("license") {
                throw WolframRunner.KernelRefused(reason: "its licence was refused. It may have expired, or too many kernels may be open.")
            }
            throw WolframRunner.KernelRefused(reason: reason.isEmpty ? "it stopped without an answer, which usually means it is not activated." : String(reason.prefix(200)))
        }
        return created
    }

    private func waitForLine(matching target: String, in worker: WorkerSession, timeout: TimeInterval) async throws -> String? {
        let (lines, end, stalled) = (worker.lines, Subprocess.Once(), Subprocess.Flag())
        // A worker that says nothing leaves the reader waiting, so the clock itself ends the wait.
        let clock = Task {
            try await Task.sleep(for: .seconds(timeout))
            if end.take() { lines.finish() }
        }
        let (pid, stallTime) = (worker.process.processIdentifier, stallTime)
        let watcher = Task {
            try await Subprocess.Stall.wait(for: pid, seconds: stallTime)
            stalled.set()
            if end.take() { lines.finish() }
        }
        defer {
            clock.cancel()
            watcher.cancel()
        }
        return try await withTaskCancellationHandler {
            var found: String?
            while let line = await lines.nextLine() {
                if line.trimmingCharacters(in: .whitespacesAndNewlines) == target { found = line; break }
            }
            guard end.take() else {
                if stalled.isSet { throw WolframRunner.Stalled() }
                throw QuodError("Wolfram ran past \(Int(timeout)) seconds and was stopped.")
            }
            return found
        } onCancel: {
            Task { await self.shutdown() }
        }
    }
}
