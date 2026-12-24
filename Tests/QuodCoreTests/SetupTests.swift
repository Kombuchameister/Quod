import AppKit
import XCTest
@testable import Quod
@testable import QuodCore

/// What someone meets who sets Quod up for the first time.
final class SetupTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "quod-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private func program(_ path: String, _ script: String) throws -> String {
        let file = home.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    func testProgramsOfNodeVersionManagersAreLookedFor() throws {
        XCTAssertFalse(Subprocess.toolFolders(home: home.path).contains { $0.contains("nvm") })
        for version in ["v9.1.0", "v22.3.0", "v20.11.1"] { _ = try program(".nvm/versions/node/\(version)/bin/codex", "true") }
        _ = try program(".volta/bin/codex", "true")
        let folders = Subprocess.toolFolders(home: home.path).map { $0.replacingOccurrences(of: home.path, with: "~") }
        XCTAssertEqual(folders.first, "~/.local/bin")
        XCTAssertEqual(folders.suffix(4), ["~/.volta/bin", "~/.nvm/versions/node/v22.3.0/bin", "~/.nvm/versions/node/v20.11.1/bin", "~/.nvm/versions/node/v9.1.0/bin"])
    }

    func testCodexThatIsNotSignedInIsNamed() async throws {
        let out = try program("out", "echo 'Not logged in' >&2; exit 1")
        let signedIn = try program("in", "echo 'Logged in using ChatGPT'")
        let old = try program("old", "echo 'error: unrecognized subcommand' >&2; exit 2")
        let problem = await ModelProvider.codexSignInProblem(out, environment: [:])
        XCTAssertEqual(problem, "Codex is not signed in. Run codex login in Terminal, then try again.")
        for tool in [signedIn, old] {
            let none = await ModelProvider.codexSignInProblem(tool, environment: [:])
            XCTAssertNil(none)
        }
    }

    func testTheStandInForPythonIsNotUsed() throws {
        XCTAssertFalse(Subprocess.isUsablePython("/usr/bin/python3", systemIsReal: false))
        XCTAssertEqual(Subprocess.isUsablePython("/usr/bin/python3", systemIsReal: true), FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"))
        XCTAssertTrue(Subprocess.isUsablePython(try program("python3", "true"), systemIsReal: false))
        XCTAssertFalse(Subprocess.isUsablePython(home.path + "/none", systemIsReal: true))
    }

    /// Under a name of their own in the keychain, so that no real key is touched.
    func testAKeyIsSavedReplacedAndRemoved() throws {
        // Without a default keychain, macOS would open a window and wait for an answer.
        var keychain: SecKeychain?
        try XCTSkipIf(SecKeychainCopyDefault(&keychain) != errSecSuccess, "No default keychain")
        let service = "quod.tests.\(UUID().uuidString)"
        defer { try? Keys.save("", for: .gemini, service: service) }
        XCTAssertNil(Keys.read(.gemini, service: service))
        XCTAssertNoThrow(try Keys.save("", for: .gemini, service: service), "There is nothing to remove")
        try Keys.save(" first \n", for: .gemini, service: service)
        XCTAssertEqual(Keys.read(.gemini, service: service), "first")
        try Keys.save("second", for: .gemini, service: service)
        XCTAssertEqual(Keys.read(.gemini, service: service), "second")
        try Keys.save("", for: .gemini, service: service)
        XCTAssertNil(Keys.read(.gemini, service: service))
        XCTAssertThrowsError(try Keys.check(errSecInteractionNotAllowed)) { XCTAssertTrue($0.localizedDescription.hasPrefix("The keychain did not save the key.")) }
    }

    @MainActor
    func testWhatIsSentIsSaidOnceForEachProvider() throws {
        let name = "quod-notice-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var asked: [ModelProvider] = []
        func accepted(_ provider: ModelProvider, _ answer: Bool) -> Bool {
            SendingNotice.accepted(for: provider, in: defaults) { asked.append($0); return answer }
        }
        XCTAssertFalse(accepted(.codex, false))
        XCTAssertTrue(accepted(.codex, true), "A no is not kept")
        XCTAssertTrue(accepted(.codex, false), "A yes is")
        XCTAssertTrue(accepted(.gemini, true))
        XCTAssertEqual(asked, [.codex, .codex, .gemini])
        XCTAssertTrue(SendingNotice.message(for: .codex).text.contains("OpenAI"))
    }

    @MainActor
    func testAboutLinksToTheProject() {
        var links: [URL] = []
        QuodApp.credits.enumerateAttribute(.link, in: NSRange(location: 0, length: QuodApp.credits.length)) { value, _, _ in if let url = value as? URL { links.append(url) } }
        XCTAssertEqual(links.map(\.lastPathComponent), ["Quod", "issues", "LICENSE"])
    }

    /// What Quod shows says "could not", never "couldn't". Instructions for the model are left alone, as recordings depend on them.
    func testShownTextHasNoContractions() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardizedFileURL
        let forTheModel = ["Write it so that it can be read", "Answer from what is given here", "You don't write plotting code", "An earlier answer couldn't be drawn", "The updated plot couldn't be drawn"]
        var read = 0
        for case let file as URL in try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        where file.pathExtension == "swift" && file.lastPathComponent != "Planner.swift" {
            read += 1
            for (number, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated()
            where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && !forTheModel.contains(where: line.contains) {
                XCTAssertNil(line.range(of: #""[^"]*[a-z]n['’]t\b"#, options: [.regularExpression, .caseInsensitive]), "\(file.lastPathComponent):\(number + 1): \(line)")
            }
        }
        XCTAssertGreaterThan(read, 30)
    }
}
