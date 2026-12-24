import Foundation

/// Runs SymPy (Python + NumPy + Matplotlib) in a macOS sandbox (`sandbox_sympy.sb`) without network or personal file access.
public struct SymPyRunner: Sendable {
    public struct Answer: Sendable {
        public var text: String
        public var version: String
        public var pythonVersion: String
        public var pythonPath: String
        public var seconds: Double
    }

    public struct EnvironmentStatus: Sendable, Equatable {
        public var pythonPath: String
        public var pythonVersion: String
        public var sympyVersion: String
        public var numpyVersion: String
        public var matplotlibVersion: String
        public var hasNumPy: Bool
        public var hasMatplotlib: Bool
        public var isManagedVenv: Bool
        /// Whether Quod's own scripts load there. A Python can have every package and still be too old for them.
        public var loadsScripts: Bool
        public var problem: String

        public var isReadyForCheck: Bool { !sympyVersion.isEmpty && loadsScripts }
        public var isReadyForPlot: Bool { isReadyForCheck && hasNumPy && hasMatplotlib }

        public init(
            pythonPath: String,
            pythonVersion: String = "",
            sympyVersion: String = "",
            numpyVersion: String = "",
            matplotlibVersion: String = "",
            hasNumPy: Bool = false,
            hasMatplotlib: Bool = false,
            isManagedVenv: Bool = false,
            loadsScripts: Bool = true,
            problem: String = ""
        ) {
            self.pythonPath = pythonPath
            self.pythonVersion = pythonVersion
            self.sympyVersion = sympyVersion
            self.numpyVersion = numpyVersion
            self.matplotlibVersion = matplotlibVersion
            self.hasNumPy = hasNumPy
            self.hasMatplotlib = hasMatplotlib
            self.isManagedVenv = isManagedVenv
            self.loadsScripts = loadsScripts
            self.problem = problem
        }
    }

    public static let pythonPathKey = "sympy.python"

    public static var managedVenvURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return support.appending(path: "Quod/sympy-venv")
    }

    public static var managedPythonPath: String {
        managedVenvURL.appending(path: "bin/python3").path
    }

    /// Candidate Python executables to probe, with user-configured path first, then managed venv, then system/Homebrew Python.
    public static var candidates: [String] {
        var list: [String] = []
        if let custom = UserDefaults.standard.string(forKey: pythonPathKey), !custom.trimmingCharacters(in: .whitespaces).isEmpty {
            list.append(custom.trimmingCharacters(in: .whitespaces))
        }
        list.append(managedPythonPath)
        list.append(contentsOf: [
            "/opt/homebrew/bin/python3.13",
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3.11",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3.13",
            "/usr/local/bin/python3.12",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ])
        var seen = Set<String>()
        return list.filter { !$0.isEmpty && Subprocess.isUsablePython($0) && seen.insert($0).inserted }
    }

    let timeLimit: Int
    let useWarmWorker: Bool

    public init(timeLimit: Int = 90, useWarmWorker: Bool = true) {
        self.timeLimit = timeLimit
        self.useWarmWorker = useWarmWorker
    }

    public static func shutdownWarmWorkers() {
        Task { await WarmSymPyPool.shared.shutdown() }
    }

    static func resource(_ name: String) throws -> URL {
        if let url = Bundle.main.resourceURL?.appending(path: name), FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        guard let url = Bundle.module.url(forResource: name, withExtension: nil) else {
            throw QuodError("Quod's file \(name) is missing.")
        }
        return url
    }

    /// Probes a specific Python executable for Python, SymPy, NumPy, and Matplotlib versions, and loads Quod's own scripts with it.
    public static func test(_ pythonPath: String) async -> EnvironmentStatus {
        do { return await test(pythonPath, scripts: try resource("sympy_worker.py").resolvingSymlinksInPath().deletingLastPathComponent()) } catch {
            return EnvironmentStatus(pythonPath: pythonPath, loadsScripts: false, problem: error.localizedDescription)
        }
    }

    static func test(_ pythonPath: String, scripts: URL) async -> EnvironmentStatus {
        let isManaged = URL(fileURLWithPath: pythonPath).standardizedFileURL.path == URL(fileURLWithPath: managedPythonPath).standardizedFileURL.path
        guard FileManager.default.isExecutableFile(atPath: pythonPath) else {
            return EnvironmentStatus(pythonPath: pythonPath, isManagedVenv: isManaged, problem: "Python executable not found.")
        }
        let probe = #"""
import json, os, sys
out = {"python": f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}", "sympy": "", "numpy": "", "matplotlib": ""}
for pkg in ("sympy", "numpy", "matplotlib"):
    try:
        mod = __import__(pkg)
        out[pkg] = getattr(mod, "__version__", "")
    except Exception:
        pass
out["folders"] = [path for path in sys.path if path and os.path.exists(path)]
out["scripts"] = ""
if out["sympy"]:
    sys.path.insert(0, sys.argv[1])
    try:
        import sympy_worker
        if out["numpy"] and out["matplotlib"]:
            import sympy_plot
    except Exception as error:
        out["scripts"] = f"{type(error).__name__}: {error}"
print(json.dumps(out))
"""#
        let dir = FileManager.default.temporaryDirectory
        var env = Subprocess.environment()
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        do {
            let output = try await Subprocess.run(pythonPath, ["-B", "-c", probe, scripts.path], environment: env, directory: dir, timeout: 30)
            if output.timedOut {
                return EnvironmentStatus(pythonPath: pythonPath, isManagedVenv: isManaged, problem: "Timed out checking Python environment.")
            }
            guard output.status == 0,
                  let parsed = try? JSONValue.parse(output.out),
                  parsed.objectValue != nil else {
                let errText = String(decoding: output.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return EnvironmentStatus(
                    pythonPath: pythonPath,
                    isManagedVenv: isManaged,
                    problem: errText.isEmpty ? "Python failed to run." : String(errText.prefix(200))
                )
            }
            let pyVer = parsed["python"]?.stringValue ?? ""
            let sympyVer = parsed["sympy"]?.stringValue ?? ""
            let npVer = parsed["numpy"]?.stringValue ?? ""
            let mplVer = parsed["matplotlib"]?.stringValue ?? ""
            let scriptProblem = parsed["scripts"]?.stringValue ?? ""
            var problem = ""
            if sympyVer.isEmpty {
                problem = "SymPy is not installed in this Python environment."
            } else if !scriptProblem.isEmpty {
                problem = "Quod's checker does not load with Python \(pyVer) and SymPy \(sympyVer). \(String(scriptProblem.prefix(200)))"
            } else if npVer.isEmpty || mplVer.isEmpty {
                let missing = [npVer.isEmpty ? "NumPy" : nil, mplVer.isEmpty ? "Matplotlib" : nil].compactMap { $0 }.joined(separator: " and ")
                problem = "\(missing) missing (required for plotting)."
            }
            let status = EnvironmentStatus(
                pythonPath: pythonPath,
                pythonVersion: pyVer,
                sympyVersion: sympyVer,
                numpyVersion: npVer,
                matplotlibVersion: mplVer,
                hasNumPy: !npVer.isEmpty,
                hasMatplotlib: !mplVer.isEmpty,
                isManagedVenv: isManaged,
                loadsScripts: scriptProblem.isEmpty,
                problem: problem
            )
            KnownPythons.shared.remember(status, folders: parsed["folders"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            return status
        } catch {
            return EnvironmentStatus(pythonPath: pythonPath, isManagedVenv: isManaged, problem: error.localizedDescription)
        }
    }

    /// Finds the best working Python executable matching requirements (check vs plot).
    public static func resolvePython(requirePlot: Bool = false) async -> (path: String, status: EnvironmentStatus)? {
        func isReady(_ status: EnvironmentStatus) -> Bool { requirePlot ? status.isReadyForPlot : status.isReadyForCheck }
        for path in candidates {
            if let known = KnownPythons.shared.status(of: path), isReady(known) { return (path, known) }
            let status = await test(path)
            if isReady(status) { return (path, status) }
        }
        return nil
    }

    /// What `test` found, which holds until a folder that Python loads from changes. Finding it out imports every package, which
    /// takes about half a second, and each check needs to know it several times.
    final class KnownPythons: @unchecked Sendable {
        static let shared = KnownPythons()
        private let lock = NSLock()
        private var found: [String: (status: EnvironmentStatus, marks: [String: [Int]])] = [:]

        func status(of path: String) -> EnvironmentStatus? {
            guard let known = lock.withLock({ found[path] }), known.marks.allSatisfy({ Self.mark($0.key) == $0.value }) else { return nil }
            return known.status
        }

        func remember(_ status: EnvironmentStatus, folders: [String]) {
            let marks = Dictionary((folders + [status.pythonPath]).map { ($0, Self.mark($0)) }) { first, _ in first }
            lock.withLock { found[status.pythonPath] = status.isReadyForCheck && !folders.isEmpty ? (status, marks) : nil }
        }

        func forget(_ path: String) { lock.withLock { found[path] = nil } }

        /// Changes when something is put into the folder or taken out, as installing, upgrading and removing a package do.
        private static func mark(_ path: String) -> [Int] {
            var info = stat()
            return stat(path, &info) == 0 ? [Int(info.st_ino), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec] : []
        }
    }

    /// The versions Quod's tests have passed with, so that a later release of one of them does not break new setups. NumPy and Matplotlib
    /// have none that runs on both old and new Pythons. A Python newer than all of these gets the newest.
    static let packages = [
        "sympy==1.14.0",
        "numpy==2.0.2; python_version < '3.11'",
        "numpy==2.4.6; python_version >= '3.11' and python_version < '3.15'",
        "numpy; python_version >= '3.15'",
        "matplotlib==3.9.4; python_version < '3.11'",
        "matplotlib==3.11.2; python_version >= '3.11' and python_version < '3.15'",
        "matplotlib; python_version >= '3.15'",
    ]

    /// Creates or replaces the managed SymPy venv under `~/Library/Application Support/Quod/sympy-venv`.
    /// Prefers `uv` for fast installation; falls back to `python3 -m venv` + `pip`.
    public static func installManagedEnvironment(progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> EnvironmentStatus {
        let fm = FileManager.default
        let venvURL = managedVenvURL
        let parentDir = venvURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        shutdownWarmWorkers()
        if fm.fileExists(atPath: venvURL.path) {
            try fm.removeItem(at: venvURL)
        }

        let env = Subprocess.environment(keeping: ["SSL_CERT_FILE", "REQUESTS_CA_BUNDLE"])
        let preferredPythons = [
            "/opt/homebrew/bin/python3.13",
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3.11",
            "/usr/local/bin/python3.13",
            "/usr/local/bin/python3.12",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ].filter { Subprocess.isUsablePython($0) }

        do {
            if let uvPath = Subprocess.find("uv") {
                progress("Creating Python environment with uv…")
                var venvArgs = ["venv", venvURL.path]
                if let py313 = preferredPythons.first(where: { $0.contains("3.13") || $0.contains("3.12") || $0.contains("3.11") }) {
                    venvArgs.append(contentsOf: ["--python", py313])
                }
                let venvOut = try await Subprocess.run(uvPath, venvArgs, environment: env, directory: parentDir, timeout: 120)
                guard venvOut.status == 0, !venvOut.timedOut else {
                    let msg = String(decoding: venvOut.err + venvOut.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw QuodError("Failed to create SymPy environment. \(String(msg.prefix(300)))")
                }

                progress("Installing SymPy, NumPy, and Matplotlib…")
                let installArgs = ["pip", "install", "--python", managedPythonPath] + packages
                let installOut = try await Subprocess.run(uvPath, installArgs, environment: env, directory: parentDir, timeout: 300)
                guard installOut.status == 0, !installOut.timedOut else {
                    let msg = String(decoding: installOut.err + installOut.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw QuodError("Failed to install SymPy packages. \(String(msg.prefix(300)))")
                }
            } else if let basePython = preferredPythons.first {
                progress("Creating Python environment…")
                let venvOut = try await Subprocess.run(basePython, ["-m", "venv", venvURL.path], environment: env, directory: parentDir, timeout: 120)
                guard venvOut.status == 0, !venvOut.timedOut else {
                    let msg = String(decoding: venvOut.err + venvOut.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw QuodError("Failed to create Python virtual environment. \(String(msg.prefix(300)))")
                }

                progress("Installing SymPy, NumPy, and Matplotlib…")
                let pipOut = try await Subprocess.run(
                    managedPythonPath,
                    ["-m", "pip", "install", "--upgrade", "pip"] + packages,
                    environment: env,
                    directory: parentDir,
                    timeout: 420
                )
                guard pipOut.status == 0, !pipOut.timedOut else {
                    let msg = String(decoding: pipOut.err + pipOut.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw QuodError("Failed to install SymPy packages. \(String(msg.prefix(300)))")
                }
            } else {
                throw QuodError("No Python 3 was found on this Mac. Run xcode-select --install in Terminal to get Apple's, then try again.")
            }

            progress("Verifying SymPy environment…")
            let status = await test(managedPythonPath)
            guard status.isReadyForPlot else {
                throw QuodError("SymPy environment installed but failed verification: \(status.problem)")
            }
            return status
        } catch {
            try? fm.removeItem(at: venvURL)
            throw error
        }
    }

    public static func removeManagedEnvironment() throws {
        shutdownWarmWorkers()
        let fm = FileManager.default
        if fm.fileExists(atPath: managedVenvURL.path) {
            try fm.removeItem(at: managedVenvURL)
        }
    }

    public func run(request: JSONValue, requirePlot: Bool = false) async throws -> Answer {
        guard let resolved = await Self.resolvePython(requirePlot: requirePlot) else {
            let need = requirePlot ? "SymPy, NumPy, and Matplotlib" : "SymPy"
            throw QuodError("\(need) is not set up yet. Open Settings → Math Engine to install SymPy automatically or choose a Python path.")
        }
        do { return try await run(request: request, on: resolved.path) } catch let error as QuodError {
            // The environment may be what is broken, so it is looked at again next time.
            KnownPythons.shared.forget(resolved.path)
            throw error
        }
    }

    /// Gets the worker that the next job will use ready for it.
    static func prepare(_ name: String, request: JSONValue, requirePlot: Bool) async {
        guard let python = await resolvePython(requirePlot: requirePlot) else { return }
        await WarmSymPyPool.shared.prepare(name, request: request, on: python.path)
    }

    public func run(request: JSONValue, on pythonPath: String) async throws -> Answer {
        // The warm worker takes one job at a time, so one that would wait gets a process of its own.
        if useWarmWorker, await !WarmSymPyPool.shared.isWorking {
            return try await WarmSymPyPool.shared.run(request: request, on: pythonPath, timeLimit: timeLimit)
        }
        return try await runOneShot(request: request, on: pythonPath)
    }

    private func runOneShot(request: JSONValue, on pythonPath: String) async throws -> Answer {
        let files = FileManager.default
        let made = files.temporaryDirectory.appending(path: "quod-sympy-\(UUID().uuidString)")
        try files.createDirectory(at: made, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: made) }
        guard let real = realpath(made.path, nil) else {
            throw QuodError("Could not make a folder for SymPy.")
        }
        let work = String(cString: real)
        free(real)

        let mplConfig = work + "/mplconfig"
        let xdgCache = work + "/cache"
        try? files.createDirectory(atPath: mplConfig, withIntermediateDirectories: true)
        try? files.createDirectory(atPath: xdgCache, withIntermediateDirectories: true)
        try request.data().write(to: URL(fileURLWithPath: work + "/req.json"))

        let worker = try Self.resource("sympy_worker.py").resolvingSymlinksInPath()
        let sandbox = try Self.resource("sandbox_sympy.sb").resolvingSymlinksInPath()
        var environment = Subprocess.environment()
        environment["QUOD_SYMPY_REQ"] = work + "/req.json"
        environment["QUOD_SYMPY_RES"] = work + "/res.json"
        environment["QUOD_SYMPY_TIME_LIMIT"] = String(timeLimit)
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["TMPDIR"] = work
        environment["MPLCONFIGDIR"] = mplConfig
        environment["XDG_CACHE_HOME"] = xdgCache

        let output = try await Subprocess.run("/usr/bin/sandbox-exec", [
            "-f", sandbox.path,
            "-D", "HOME=" + NSHomeDirectory(),
            "-D", "HOST=" + worker.deletingLastPathComponent().path,
            "-D", "WORK_DIR=" + work,
            pythonPath, "-B", "-u", worker.path,
        ], environment: environment, directory: URL(fileURLWithPath: work), timeout: TimeInterval(timeLimit) + 15)

        if output.timedOut {
            throw QuodError("SymPy ran past \(timeLimit) seconds and was stopped.")
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: work + "/res.json")), !data.isEmpty else {
            let said = String(decoding: output.out + output.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw QuodError(said.isEmpty ? "SymPy stopped without an answer." : String(said.prefix(300)))
        }
        let answer = try JSONValue.parse(data)
        guard answer["ok"]?.boolValue == true, let text = answer["text"]?.stringValue else {
            throw WolframRefusal(message: answer["error"]?.stringValue ?? "SymPy gave no answer.", fromSymPy: true)
        }
        return Answer(
            text: text,
            version: answer["version"]?.stringValue ?? "",
            pythonVersion: answer["python"]?.stringValue ?? "",
            pythonPath: pythonPath,
            seconds: answer["seconds"]?.doubleValue ?? 0
        )
    }

    // MARK: - Standalone Python Scripts

    /// Fallback pure-SymPy check script generator when a live worker response didn't provide one.
    public static func standaloneCheckScript(steps: [PlannedStep], context: [ContextItem], results: [StepResult] = []) -> String {
        var lines: [String] = [
            "from sympy import *",
            "",
        ]
        if let firstBlock = results.compactMap({ $0.statement.isEmpty ? $0.evaluated : $0.statement }).first, !firstBlock.isEmpty {
            lines.append(firstBlock)
            return lines.joined(separator: "\n")
        }
        let used = context.filter(\.isEnabled)
        let definitions = used.filter { $0.kind == .definition && !$0.isClaim }
        let assumptions = Checker.assumed(steps, used)
        if !assumptions.isEmpty {
            lines.append("# Assumptions: " + assumptions.map(\.code).joined(separator: ", "))
        }
        for d in definitions {
            lines.append("# \(d.code)")
        }
        for (idx, step) in steps.enumerated() {
            if steps.count > 1 { lines.append("# Step \(idx + 1)") }
            if let claim = step.claim, !claim.isEmpty {
                lines.append("print(simplify(\(basicPyExpr(claim))))")
            } else if !step.left.isEmpty && !step.right.isEmpty {
                lines.append("print(simplify(Eq(\(basicPyExpr(step.left)), \(basicPyExpr(step.right)))))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Fallback standalone Python/Matplotlib plotting script generator when a live worker response didn't provide one.
    public static func standalonePlotScript(_ plan: PlotPlan) -> String {
        var lines: [String] = [
            "from sympy import *",
            "import numpy as np",
            "import matplotlib.pyplot as plt",
            "",
        ]
        let varNames = plan.variables.map { basicPyIdent($0.name) }
        if !varNames.isEmpty {
            lines.append("\(varNames.joined(separator: ", ")) = symbols('\(varNames.joined(separator: " "))', real=True)")
        }
        for p in plan.parameters {
            lines.append("\(basicPyIdent(p.name)) = \(basicPyExpr(p.value))")
        }
        for (idx, curve) in plan.curves.enumerated() {
            lines.append("expr_\(idx + 1) = \(basicPyExpr(curve.wolfram))")
        }
        if plan.kind == .line, let v = plan.variables.first {
            let vn = basicPyIdent(v.name)
            lines.append("xs = np.linspace(\(basicPyExpr(v.from)), \(basicPyExpr(v.to)), 600)")
            lines.append("plt.figure(figsize=(6.4, 4.4))")
            for idx in plan.curves.indices {
                lines.append("plt.plot(xs, np.real(lambdify(\(vn), expr_\(idx + 1), 'numpy')(xs)))")
            }
            lines.append("plt.grid(True, linestyle=':', alpha=0.5)")
        }
        lines.append("plt.tight_layout()")
        lines.append("plt.show()")
        return lines.joined(separator: "\n")
    }

    private static func basicPyIdent(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "Subscript[", with: "")
            .replacingOccurrences(of: ",", with: "_")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\"", with: "")
    }

    private static func basicPyExpr(_ raw: String) -> String {
        raw.replacingOccurrences(of: "^", with: "**")
            .replacingOccurrences(of: "Pi", with: "pi")
            .replacingOccurrences(of: "Sin[", with: "sin(")
            .replacingOccurrences(of: "Cos[", with: "cos(")
            .replacingOccurrences(of: "Exp[", with: "exp(")
            .replacingOccurrences(of: "Sqrt[", with: "sqrt(")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
    }
}

/// Maintains a single warm sandboxed Python/SymPy worker to avoid import overhead (SymPy/NumPy/Matplotlib).
/// Automatically shuts down after `idleTimeout` seconds of inactivity and cleanly respawns on crash/timeout/cancel.
public actor WarmSymPyPool {
    public static let shared = WarmSymPyPool(idleTimeout: 300)

    private let idleTimeout: TimeInterval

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
        let pythonPath: String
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

        init(pythonPath: String, process: Process, workDir: String, stdinHandle: FileHandle, stdoutHandle: FileHandle, stderrHandle: FileHandle, lines: LineReader, stderr: ErrorCollector) {
            self.pythonPath = pythonPath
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

    public init(idleTimeout: TimeInterval = 300) {
        self.idleTimeout = max(0.5, idleTimeout)
    }

    public var isRunning: Bool {
        session?.isAlive == true
    }

    /// Whether a job that came now would have to wait for another job. Waiting for what `prepare` began is quicker than starting anew.
    var isWorking: Bool { isBusy && (!isPreparing || !queue.isEmpty) }

    /// Starts the worker and runs `request` on it while something else is waited for, so that the job to come finds it loaded. It
    /// stops when nothing comes, as after any job.
    func prepare(_ name: String, request: JSONValue, on pythonPath: String) async {
        guard !isBusy else { return }
        (isBusy, isPreparing) = (true, true)
        defer {
            isPreparing = false
            finish()
        }
        idleTask?.cancel()
        idleTask = nil
        if let session, session.pythonPath == pythonPath, session.isAlive, session.prepared.contains(name) { return }
        if (try? await perform(request: request, on: pythonPath, timeLimit: 30)) != nil { session?.prepared.insert(name) }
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

    func run(request: JSONValue, on pythonPath: String, timeLimit: Int) async throws -> SymPyRunner.Answer {
        await acquire()
        defer { finish() }
        try Task.checkCancellation()
        idleTask?.cancel()
        idleTask = nil
        return try await perform(request: request, on: pythonPath, timeLimit: timeLimit)
    }

    private func perform(request: JSONValue, on pythonPath: String, timeLimit: Int) async throws -> SymPyRunner.Answer {
        let worker = try await ensureSession(for: pythonPath)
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

        try request.data().write(to: URL(fileURLWithPath: reqPath))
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
            throw QuodError(reason.isEmpty ? "The warm SymPy worker stopped unexpectedly." : String(reason.prefix(250)))
        }

        let expected = "QUOD_DONE \(requestID)"
        let doneLine: String?
        do {
            doneLine = try await waitForLine(matching: expected, in: worker, timeout: TimeInterval(timeLimit) + 15)
        } catch {
            shutdown()
            throw error
        }

        guard doneLine != nil else {
            let reason = worker.stderr.text
            shutdown()
            throw QuodError(reason.isEmpty ? "The warm SymPy worker stopped without an answer." : String(reason.prefix(250)))
        }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: resPath)), !data.isEmpty else {
            let reason = worker.stderr.text
            shutdown()
            throw QuodError(reason.isEmpty ? "SymPy stopped without an answer." : String(reason.prefix(250)))
        }

        let answer = try JSONValue.parse(data)
        guard answer["ok"]?.boolValue == true, let text = answer["text"]?.stringValue else {
            throw WolframRefusal(message: answer["error"]?.stringValue ?? "SymPy gave no answer.", fromSymPy: true)
        }
        return SymPyRunner.Answer(
            text: text,
            version: answer["version"]?.stringValue ?? "",
            pythonVersion: answer["python"]?.stringValue ?? "",
            pythonPath: pythonPath,
            seconds: answer["seconds"]?.doubleValue ?? 0
        )
    }

    private func ensureSession(for pythonPath: String) async throws -> WorkerSession {
        if let existing = session, existing.pythonPath == pythonPath, existing.isAlive {
            return existing
        }
        shutdown()

        let files = FileManager.default
        let made = files.temporaryDirectory.appending(path: "quod-sympy-warm-\(UUID().uuidString)")
        try files.createDirectory(at: made, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let real = realpath(made.path, nil) else {
            try? files.removeItem(at: made)
            throw QuodError("Could not make a folder for SymPy.")
        }
        let work = String(cString: real)
        free(real)

        let mplConfig = work + "/mplconfig"
        let xdgCache = work + "/cache"
        try? files.createDirectory(atPath: mplConfig, withIntermediateDirectories: true)
        try? files.createDirectory(atPath: xdgCache, withIntermediateDirectories: true)

        let workerScript: URL
        let sandboxProfile: URL
        do {
            workerScript = try SymPyRunner.resource("sympy_worker.py").resolvingSymlinksInPath()
            sandboxProfile = try SymPyRunner.resource("sandbox_sympy.sb").resolvingSymlinksInPath()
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
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = [
            "-f", sandboxProfile.path,
            "-D", "HOME=" + NSHomeDirectory(),
            "-D", "HOST=" + workerScript.deletingLastPathComponent().path,
            "-D", "WORK_DIR=" + work,
            pythonPath, "-B", "-u", workerScript.path,
        ]
        var env = Subprocess.environment()
        env["QUOD_SYMPY_DAEMON"] = "1"
        env["QUOD_SYMPY_TIME_LIMIT"] = "90"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["TMPDIR"] = work
        env["MPLCONFIGDIR"] = mplConfig
        env["XDG_CACHE_HOME"] = xdgCache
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
            throw QuodError("SymPy could not start: \(error.localizedDescription)")
        }

        let created = WorkerSession(
            pythonPath: pythonPath,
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
            throw QuodError("SymPy took too long to start.")
        }

        guard readyLine != nil else {
            let reason = stderr.text
            shutdown()
            throw QuodError(reason.isEmpty ? "SymPy stopped before becoming ready." : String(reason.prefix(250)))
        }
        return created
    }

    private func waitForLine(matching target: String, in worker: WorkerSession, timeout: TimeInterval) async throws -> String? {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask {
                    while let line = await worker.lines.nextLine() {
                        if line.trimmingCharacters(in: .whitespacesAndNewlines) == target {
                            return line
                        }
                    }
                    return nil
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    throw QuodError("SymPy ran past \(Int(timeout)) seconds and was stopped.")
                }
                let result = try await group.next() ?? nil
                group.cancelAll()
                return result
            }
        } onCancel: {
            Task { await self.shutdown() }
        }
    }
}
