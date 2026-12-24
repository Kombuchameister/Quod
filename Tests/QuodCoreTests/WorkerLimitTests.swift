import XCTest
@testable import QuodCore

/// What the Wolfram worker refuses to run, and what its sandbox lets a program write. Only files in a temporary folder are touched.
final class WorkerLimitTests: XCTestCase {
    private var box: URL!
    override func setUpWithError() throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "quod-limits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(made.path, nil))
        box = URL(fileURLWithPath: String(cString: real))
        free(real)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: box) }

    private func refusal(_ code: String) async throws -> String? {
        do { _ = try await WolframRunner().run(code); return nil } catch let refusal as WolframRefusal { return refusal.message }
    }

    func testFunctionsThatReachFilesOrEvaluateTextAreRefused() async throws {
        _ = try wolframKernel()
        let from = box.appending(path: "from"), to = box.appending(path: "to")
        try FileManager.default.createDirectory(at: from, withIntermediateDirectories: true)
        try "one".write(to: from.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        for code in [#"CopyDirectory["\#(from.path)", "\#(to.path)"]"#, #"BinaryReadList["\#(from.path)/a.txt"]"#, #"FindList["\#(from.path)/a.txt", "one"]"#,
                     #"TemplateApply[StringTemplate["<* 1 + 1 *>"]]"#, #"FileHash["\#(from.path)/a.txt"]"#, #"RenameDirectory["\#(from.path)", "\#(to.path)"]"#] {
            let said = try await refusal(code)
            XCTAssertTrue(said?.hasPrefix("Not allowed on this host") ?? false, "\(code): \(said ?? "it ran")")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: to.path))
        // Named only, not run.
        for name in ["CreateArchive", "ExtractArchive", "FilePrint", "FileTemplateApply", "XMLTemplate", "Splice", "Encode", "BinaryRead", "OpenTemporary", "LinkOpen", "LinkWrite",
                     "NotebookEvaluate", "FrontEndExecute", "CreateNotebook", "FunctionCompileExportLibrary", "LibraryLoad", "CompilationTarget", "ForeignFunctionLoad",
                     "ParallelMap", "Parallelize", "RemoteRun", "SessionSubmit", "CreateScheduledTask", "RunScheduledTask", "TaskExecute", "StartWebSession", "WebExecute",
                     "SemanticImport", "CloudObject", "CloudSave", "PersistentValue", "LocalObject", "PacletInstall", "ToHeldExpression", "SetSystemOptions", "DeviceOpen",
                     "SystemInstall", "ExternalFunction", "Input", "ImportByteArray", "SetFileDate", "$HomeDirectory", "MessageDialog"] {
            let said = try await refusal("Hold[\(name)]")
            XCTAssertTrue(said?.contains(name) ?? false, "\(name): \(said ?? "it ran")")
        }
        // Mathematics with such names, and names of the paper's own.
        for (code, value) in [("N[WeberE[0, 0, 0]]", "0."), ("Area[Parallelogram[{0, 0}, {{1, 0}, {0, 1}}]]", "1"), ("fileCount + 2 fileCount", "3*fileCount"), ("Length[Linkx + LinkY]", "2")] {
            let answer = try await WolframRunner().run(code)
            XCTAssertEqual(answer.text, value, code)
        }
    }

    /// The kernel starts, is licensed, and draws with nothing but its own folder to write to.
    func testTheKernelWorksInItsSandbox() async throws {
        _ = try wolframKernel()
        for warm in [true, false] {
            let answer = try await WolframRunner(useWarmWorker: warm).run(#"{1 + 1, StringLength[ExportString[Plot[Sin[x], {x, 0, 1}], "PNG"]] > 1000, StringLength[ExportString[Plot3D[x y, {x, 0, 1}, {y, 0, 1}], "PDF"]] > 1000, $LicenseExpirationDate > Now}"#)
            XCTAssertEqual(answer.text, "{2, True, True, True}")
        }
    }

    /// A program that does what the kernel might be made to do, in a stand-in for the home folder.
    func testTheSandboxKeepsQuodsFilesAndTheHomeFolderShut() async throws {
        let home = box.appending(path: "home"), work = box.appending(path: "work"), elsewhere = box.appending(path: "elsewhere")
        let shut = ["Library/Application Support/Quod/sympy-venv/bin", "Library/LaunchAgents", "Library/Preferences", "Library/WolframEngine/Kernel", "Library/WolframEngine/Autoload",
                    "Library/Mathematica/Kernel", "Library/Wolfram/Kernel", "Library/WolframEngine/Licensing", "Documents", "bin"].map { home.appending(path: $0) } + [elsewhere]
        for folder in shut + [work] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        func touch(_ file: URL) async throws -> Bool {
            let scripts = try WolframRunner.resource("worker.wl").resolvingSymlinksInPath().deletingLastPathComponent()
            _ = try await Subprocess.run(Subprocess.sandbox, ["-f", try WolframRunner.resource("sandbox.sb").path, "-D", "HOME=" + home.path, "-D", "HOST=" + scripts.path,
                                                              "-D", "WORK_DIR=" + work.path, "/usr/bin/touch", file.path],
                                         environment: Subprocess.environment(), directory: work, timeout: 20)
            return FileManager.default.fileExists(atPath: file.path)
        }
        for folder in shut {
            let wrote = try await touch(folder.appending(path: "probe"))
            XCTAssertFalse(wrote, folder.path)
        }
        let wrote = try await touch(work.appending(path: "probe"))
        XCTAssertTrue(wrote, "Its own folder is open")
    }
}
