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
    public init(timeLimit: Int = 90) { self.timeLimit = timeLimit }

    static func resource(_ name: String) throws -> URL {
        // In the app, the resources sit in Contents/Resources; from the command line, in the package's bundle.
        if let url = Bundle.main.resourceURL?.appending(path: name), FileManager.default.fileExists(atPath: url.path) { return url }
        guard let url = Bundle.module.url(forResource: name, withExtension: nil) else { throw QuodError("Quod's file \(name) is missing.") }
        return url
    }

    public func run(_ code: String) async throws -> Answer {
        let kernels = Self.kernels
        guard !kernels.isEmpty else {
            throw QuodError("No Wolfram kernel found. Install the free Wolfram Engine or Mathematica, or choose a kernel in Settings.")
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
            if attempt == attempts - 1 { throw QuodError("Wolfram didn't start. " + refusals.joined(separator: "\n")) }
        }
        throw CancellationError()
    }

    /// Whether a kernel runs here: its version, or else why not.
    public static func test(_ kernel: String) async -> (version: String?, problem: String) {
        do { return (try await WolframRunner(timeLimit: 30).run("\"ok\"", on: kernel).version.split(separator: " ").first.map(String.init) ?? "", "") }
        catch { return (nil, (error as? KernelRefused)?.reason ?? error.localizedDescription) }
    }

    private struct KernelRefused: Error { var reason: String }

    public static func name(_ kernel: String) -> String {
        kernel.split(separator: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) } ?? kernel
    }

    private func run(_ code: String, on kernel: String) async throws -> Answer {
        let files = FileManager.default
        let made = files.temporaryDirectory.appending(path: "quod-wolfram-\(UUID().uuidString)")
        try files.createDirectory(at: made, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: made) }
        // The sandbox goes by real paths, and the temporary folder is reached through a link.
        guard let real = realpath(made.path, nil) else { throw QuodError("Couldn't make a folder for Wolfram.") }
        let work = String(cString: real)
        free(real)
        try JSONValue.object(["code": .string(code)]).data().write(to: URL(fileURLWithPath: work + "/req.json"))

        let worker = try Self.resource("worker.wl").resolvingSymlinksInPath()
        var environment = Subprocess.environment()
        environment["QUOD_WOLFRAM_REQ"] = work + "/req.json"
        environment["QUOD_WOLFRAM_RES"] = work + "/res.json"
        environment["QUOD_WOLFRAM_TIME_LIMIT"] = String(timeLimit)
        environment["QUOD_WOLFRAM_MEMORY_LIMIT"] = "2000000000"
        let output = try await Subprocess.run("/usr/bin/sandbox-exec", [
            "-f", try Self.resource("sandbox.sb").path, "-D", "HOME=" + NSHomeDirectory(),
            "-D", "HOST=" + worker.deletingLastPathComponent().path, "-D", "WORK_DIR=" + work,
            kernel, "-noprompt", "-script", worker.path,
        ], environment: environment, directory: URL(fileURLWithPath: work), timeout: TimeInterval(timeLimit) + 15)
        if output.timedOut { throw QuodError("Wolfram ran past \(timeLimit) seconds and was stopped.") }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: work + "/res.json")), !data.isEmpty else {
            let said = String(decoding: output.out + output.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if said.contains("license") {
                throw KernelRefused(reason: "its licence was refused. It may have expired, or too many kernels may be open.")
            }
            throw KernelRefused(reason: said.isEmpty ? "it stopped without an answer, which usually means it isn't activated." : String(said.prefix(200)))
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
    public var errorDescription: String? { message }
}
