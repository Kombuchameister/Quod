import Foundation
import Security

/// A question to a model: instructions, a long text that stays the same from question to question, pictures, dynamic context, and what is asked.
struct Question: Sendable {
    var system: String
    var document: String
    var pictures: [(label: String, data: Data)]
    /// Dynamic context that changes per scan (e.g. Paper Memory, current plan JSON, clipboard selection) so `document` stays cacheable.
    var supplemental: String = ""
    var ask: String
    var schema: JSONValue
}

/// Who plans the check. Codex uses the sign-in it already has; the others need a key.
public enum ModelProvider: String, CaseIterable, Identifiable, Sendable {
    case codex, claude, gemini

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .codex: "Codex (its sign-in)"
        case .claude: "Claude API"
        case .gemini: "Gemini API"
        }
    }
    /// Who gets what is sent, for the notice shown before the first check.
    public var receiver: String {
        switch self {
        case .codex: "OpenAI through Codex"
        case .claude: "Anthropic"
        case .gemini: "Google"
        }
    }
    public var needsKey: Bool { self != .codex }
    public var defaultModel: String {
        switch self {
        case .codex: "gpt-6.1-terra"
        case .claude: "claude-sonnet-5-6"
        case .gemini: "gemini-4-carbon"
        }
    }
    public var defaultEffort: String {
        switch self {
        case .codex: "high"
        case .claude: "low"
        case .gemini: "medium"
        }
    }
    public var defaultPlotEffort: String {
        switch self {
        case .codex: "medium"
        case .claude: "low"
        case .gemini: "low"
        }
    }
    /// Whether its key is saved, or Codex is installed.
    public var isReady: Bool { needsKey ? Keys.read(self) != nil : Subprocess.find("codex") != nil }

    /// What keeps it from answering, in words, or nil. Codex is asked whether it is signed in, which sends nothing to a model.
    public func problem() async -> String? {
        if needsKey { return isReady ? nil : "Add your API key to use \(title)." }
        guard let tool = Subprocess.find("codex") else {
            return "Codex was not found on this Mac. Install it, or choose Claude or Gemini and add an API key."
        }
        return await Self.codexSignInProblem(tool, environment: Subprocess.environment(keeping: ["CODEX_HOME"]))
    }

    static func codexSignInProblem(_ tool: String, environment: [String: String]) async -> String? {
        guard let done = try? await Subprocess.run(tool, ["login", "status"], environment: environment, directory: FileManager.default.temporaryDirectory, timeout: 20),
              !done.timedOut, done.status != 0 else { return nil }
        let said = String(decoding: done.out + done.err, as: UTF8.self)
        // Another failure, as with a version that has no such command, says nothing about the sign-in.
        return said.localizedCaseInsensitiveContains("not logged in") ? "Codex is not signed in. Run codex login in Terminal, then try again." : nil
    }

    static let providerKey = "model.provider"
    public var modelKey: String { "model.\(rawValue)" }
    public var effortKey: String { "model.\(rawValue).effort" }
    public var plotEffortKey: String { "model.\(rawValue).plotEffort" }

    /// The provider set in Settings, else the first that is ready.
    public static var current: ModelProvider {
        get { UserDefaults.standard.string(forKey: providerKey).flatMap(ModelProvider.init) ?? allCases.first(where: \.isReady) ?? .claude }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerKey) }
    }

    public var model: String {
        let set = UserDefaults.standard.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return set.isEmpty ? defaultModel : set
    }

    /// How long the model may think before it answers for checks; empty for a model that takes no such setting.
    public var effort: String {
        get { UserDefaults.standard.string(forKey: effortKey) ?? defaultEffort }
        set { UserDefaults.standard.set(newValue, forKey: effortKey) }
    }

    /// How long the model may think before it answers for plots.
    public var plotEffort: String {
        get { UserDefaults.standard.object(forKey: plotEffortKey) as? String ?? defaultPlotEffort }
        set { UserDefaults.standard.set(newValue, forKey: plotEffortKey) }
    }

    public static func standardLevels(for provider: ModelProvider) -> [String] {
        switch provider {
        case .codex: ["low", "medium", "high", "xhigh"]
        case .claude: ["low", "medium", "high", "max"]
        case .gemini: ["low", "medium", "high", "xhigh"]
        }
    }

    public static func levelName(_ level: String) -> String {
        ["": "Not adjustable", "minimal": "Minimal", "low": "Low", "medium": "Medium", "high": "High", "xhigh": "Extra High", "max": "Maximum"][level] ?? level.capitalized
    }

    /// Which model answers and how long it thinks, for the menu and the results. It is never left out.
    public static func label(_ model: String, _ effort: String) -> String { effort.isEmpty ? model : "\(model), \(levelName(effort).lowercased()) thinking" }
    public var label: String { Self.label(model, effort) }
    public var plotLabel: String { Self.label(model, plotEffort) }
}

/// API keys, in this Mac's keychain.
public enum Keys {
    public static let service = "io.github.kombuchameister.quod"

    private static func query(_ provider: ModelProvider, _ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: provider.rawValue]
    }

    public static func read(_ provider: ModelProvider, service: String = service) -> String? {
        var request = query(provider, service)
        request[kSecReturnData as String] = true
        var found: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Saves a key, or removes the one that is there when given an empty one. A key that can't be replaced is left as it was.
    public static func save(_ key: String, for provider: ModelProvider, service: String = service) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = query(provider, service) as CFDictionary
        guard !trimmed.isEmpty else { return try check(SecItemDelete(place), orMissing: true) }
        let value = [kSecValueData as String: Data(trimmed.utf8)]
        let status = SecItemUpdate(place, value as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        try check(SecItemAdd(query(provider, service).merging(value) { $1 } as CFDictionary, nil))
    }

    static func check(_ status: OSStatus, orMissing: Bool = false) throws {
        if status == errSecSuccess || (orMissing && status == errSecItemNotFound) { return }
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)."
        throw QuodError("The keychain did not save the key. \(reason)")
    }
}

/// Asks a model and returns the JSON object it answers with.
struct ModelClient: Sendable {
    var provider: ModelProvider
    var model: String
    /// Where the API requests go; tests point it at a server of their own.
    var base: URL?
    var key: String?
    /// How long the model may think before it answers; empty leaves it to the model.
    var effort: String
    /// Answers in the model's place, when a check is recorded or repeated.
    var standIn: (@Sendable (Question) async throws -> (answer: JSONValue, model: String))?

    init(_ provider: ModelProvider = .current, model: String? = nil, effort: String? = nil, base: URL? = nil, key: String? = nil) {
        (self.provider, self.model, self.effort, self.base, self.key) = (provider, model ?? provider.model, effort ?? provider.effort, base, key)
    }

    func ask(_ question: Question) async throws -> (answer: JSONValue, model: String) {
        if let standIn { return try await standIn(question) }
        return switch provider {
        case .codex: try await codex(question)
        case .claude: try await claude(question)
        case .gemini: try await gemini(question)
        }
    }

    private func object(_ text: String?) throws -> JSONValue {
        guard let text, let value = JSONValue.object(in: text) else { throw QuodError("\(provider.title) did not answer in the form asked for.") }
        return value
    }

    // MARK: Claude

    static func claudeContent(_ question: Question) -> JSONValue {
        var blocks: [JSONValue] = []
        if !question.document.isEmpty {
            blocks.append(.object(["type": .string("text"), "text": .string(question.document), "cache_control": .object(["type": .string("ephemeral")])]))
        }
        for picture in question.pictures {
            blocks.append(.object(["type": .string("text"), "text": .string(picture.label)]))
            blocks.append(.object(["type": .string("image"), "source": .object([
                "type": .string("base64"), "media_type": .string(mediaType(picture.data)), "data": .string(picture.data.base64EncodedString())])]))
        }
        if !question.supplemental.isEmpty {
            blocks.append(.object(["type": .string("text"), "text": .string(question.supplemental)]))
        }
        blocks.append(.object(["type": .string("text"), "text": .string(question.ask)]))
        return .array(blocks)
    }

    static func mediaType(_ data: Data) -> String { data.first == 0x89 ? "image/png" : "image/jpeg" }

    static func claudeRequest(_ question: Question, model: String, effort: String) -> JSONValue {
        var output: [String: JSONValue] = ["format": .object(["type": .string("json_schema"), "schema": question.schema])]
        if !effort.isEmpty { output["effort"] = .string(effort) }
        return .object([
            "model": .string(model), "max_tokens": .number(16_000), "system": .string(question.system),
            "messages": .array([.object(["role": .string("user"), "content": claudeContent(question)])]),
            "output_config": .object(output),
            "fallbacks": .string("default"),
        ])
    }

    private func claude(_ question: Question) async throws -> (JSONValue, String) {
        guard let key = key ?? Keys.read(.claude) else { throw QuodError("Add a Claude API key in Settings.") }
        let url = (base ?? URL(string: "https://api.anthropic.com")!).appending(path: "v1/messages")
        let reply = try await post(url, Self.claudeRequest(question, model: model, effort: effort), headers: [
            "x-api-key": key, "anthropic-version": "2026-10-21", "anthropic-beta": "server-side-fallback-2026-07-01"])
        switch reply["stop_reason"]?.stringValue {
        case "refusal": throw QuodError("Claude declined this request.")
        case "max_tokens": throw QuodError("Claude's answer was cut off. Select a shorter piece.")
        case "schema_enforcement_failed": throw QuodError("Claude's answer did not fit the form asked for. Try again.")
        default: break
        }
        let text = reply["content"]?.arrayValue?.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }.joined()
        return (try object(text), reply["model"]?.stringValue ?? model)
    }

    // MARK: Codex

    /// Codex is an agent, and even its read-only sandbox lets it read this Mac's files and send them along. A paper's text could ask it to.
    /// So everything it could do so with is off: it only answers. Without its host, the tool that runs commands refuses.
    static let codexLocks = ["code_mode_host", "shell_tool", "unified_exec", "view_image", "apps", "plugins", "remote_plugin", "multi_agent", "image_generation",
                             "browser_use", "browser_use_external", "in_app_browser", "computer_use", "memories", "goals", "skill_search"]
        .flatMap { ["-c", "features.\($0)=false"] } + ["-c", "web_search=\"disabled\""]

    private func codex(_ question: Question) async throws -> (JSONValue, String) {
        guard let tool = Subprocess.find("codex") else { throw QuodError("Codex is not installed. Choose another model in Settings.") }
        let files = FileManager.default
        let box = files.temporaryDirectory.appending(path: "quod-codex-\(UUID().uuidString)")
        try files.createDirectory(at: box, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: box) }
        try question.schema.data().write(to: box.appending(path: "schema.json"))
        var arguments = ["exec", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules", "-s", "read-only",
                         "--output-schema", box.appending(path: "schema.json").path, "-o", box.appending(path: "answer.json").path]
        arguments += ["-m", model]
        if !effort.isEmpty { arguments += ["-c", "model_reasoning_effort=\"\(effort)\""] }
        arguments += Self.codexLocks
        for (index, picture) in question.pictures.enumerated() {
            let file = box.appending(path: "picture\(index + 1).\(picture.data.first == 0x89 ? "png" : "jpg")")
            try picture.data.write(to: file)
            arguments += ["-i", file.path]
        }
        let labels = question.pictures.enumerated().map { "Picture \($0.offset + 1): \($0.element.label)" }.joined(separator: "\n")
        var promptParts = [question.system, "Answer from what is given here. Don't run commands or open files.", question.document, labels]
        if !question.supplemental.isEmpty { promptParts.append(question.supplemental) }
        promptParts.append(question.ask)
        let prompt = promptParts.joined(separator: "\n\n")
        let output = try await Subprocess.run(tool, arguments + ["-"], environment: Subprocess.environment(keeping: ["CODEX_HOME"]), directory: box,
                                              input: Data(prompt.utf8), timeout: 300)
        if output.timedOut { throw QuodError("Codex did not answer within five minutes.") }
        guard let answer = try? String(contentsOf: box.appending(path: "answer.json"), encoding: .utf8) else {
            if let problem = await ModelProvider.codexSignInProblem(tool, environment: Subprocess.environment(keeping: ["CODEX_HOME"])) { throw QuodError(problem) }
            throw QuodError("Codex stopped without an answer. " + String(decoding: output.err, as: UTF8.self).suffix(300))
        }
        let log = String(decoding: output.err + output.out, as: UTF8.self)
        let named = log.components(separatedBy: .newlines).first { $0.hasPrefix("model: ") }?.dropFirst(7)
        return (try object(answer), named.map(String.init) ?? model)
    }

    // MARK: Gemini

    static func geminiRequest(_ question: Question, effort: String) throws -> JSONValue {
        func text(_ value: String) -> JSONValue { .object(["text": .string(value)]) }
        var parts = question.document.isEmpty ? [] : [text(question.document)]
        for picture in question.pictures {
            parts += [text(picture.label), .object(["inlineData": .object(["mimeType": .string(mediaType(picture.data)), "data": .string(picture.data.base64EncodedString())])])]
        }
        if !question.supplemental.isEmpty {
            parts.append(text(question.supplemental))
        }
        parts.append(text(question.ask + "\n\nAnswer with one JSON object of this schema:\n" + String(decoding: try question.schema.data(), as: UTF8.self)))
        var settings: [String: JSONValue] = ["responseMimeType": .string("application/json")]
        if !effort.isEmpty { settings["thinkingConfig"] = .object(["thinkingLevel": .string(effort.uppercased())]) }
        return .object([
            "systemInstruction": .object(["parts": .array([text(question.system)])]),
            "contents": .array([.object(["role": .string("user"), "parts": .array(parts)])]),
            "generationConfig": .object(settings),
        ])
    }

    private func gemini(_ question: Question) async throws -> (JSONValue, String) {
        guard let key = key ?? Keys.read(.gemini) else { throw QuodError("Add a Gemini API key in Settings.") }
        let url = (base ?? URL(string: "https://generativelanguage.googleapis.com")!).appending(path: "v1beta/models/\(model):generateContent")
        let reply = try await post(url, try Self.geminiRequest(question, effort: effort), headers: ["x-goog-api-key": key])
        let parts = reply["candidates"]?.arrayValue?.first?["content"]?["parts"]?.arrayValue ?? []
        let text = parts.filter { $0["thought"]?.boolValue != true }.compactMap { $0["text"]?.stringValue }.joined()
        return (try object(text), reply["modelVersion"]?.stringValue ?? model)
    }

    private func post(_ url: URL, _ body: JSONValue, headers: [String: String]) async throws -> JSONValue {
        var request = URLRequest(url: url, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.httpBody = try body.data()
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = try? JSONValue.parse(data)
        guard status == 200, let reply else {
            throw QuodError("\(provider.title) answered \(status): " + (reply?["error"]?["message"]?.stringValue ?? "no reason given"))
        }
        return reply
    }
}
