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

/// Who plans the check. The command line tools use the sign-in they already have; the others need a key.
public enum ModelProvider: String, CaseIterable, Identifiable, Sendable {
    case codex, claudeCode, claude, gemini

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .claudeCode: "Claude Code (its sign-in)"
        case .codex: "Codex (its sign-in)"
        case .claude: "Claude API"
        case .gemini: "Gemini API"
        }
    }
    public var needsKey: Bool { self == .claude || self == .gemini }
    public var defaultModel: String {
        switch self {
        case .claudeCode, .claude: "claude-sonnet-5-6"
        case .codex: "gpt-6.1-terra"
        case .gemini: "gemini-4-carbon"
        }
    }
    public var defaultEffort: String {
        switch self {
        case .codex: "high"
        case .claudeCode, .claude: "low"
        case .gemini: "medium"
        }
    }
    public var defaultPlotEffort: String {
        switch self {
        case .codex: "medium"
        case .claudeCode, .claude: "low"
        case .gemini: "low"
        }
    }
    var tool: String? { self == .claudeCode ? "claude" : self == .codex ? "codex" : nil }

    public var isReady: Bool { needsKey ? Keys.read(self) != nil : tool.flatMap(Subprocess.find) != nil }

    static let providerKey = "model.provider"
    public var modelKey: String { "model.\(rawValue)" }
    public var effortKey: String { "model.\(rawValue).effort" }
    public var plotEffortKey: String { "model.\(rawValue).plotEffort" }

    /// The provider set in Settings, else the first that is ready.
    public static var current: ModelProvider {
        get { UserDefaults.standard.string(forKey: providerKey).flatMap(ModelProvider.init) ?? allCases.first(where: \.isReady) ?? .claudeCode }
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
        case .claudeCode, .claude: ["low", "medium", "high", "max"]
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
    private static func query(_ provider: ModelProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.quod", kSecAttrAccount as String: provider.rawValue]
    }

    public static func read(_ provider: ModelProvider) -> String? {
        var request = query(provider)
        request[kSecReturnData as String] = true
        var found: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func save(_ key: String, for provider: ModelProvider) {
        SecItemDelete(query(provider) as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var item = query(provider)
        item[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(item as CFDictionary, nil)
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

    init(_ provider: ModelProvider = .current, model: String? = nil, effort: String? = nil, base: URL? = nil, key: String? = nil) {
        (self.provider, self.model, self.effort, self.base, self.key) = (provider, model ?? provider.model, effort ?? provider.effort, base, key)
    }

    func ask(_ question: Question) async throws -> (answer: JSONValue, model: String) {
        switch provider {
        case .claudeCode: try await claudeCode(question)
        case .codex: try await codex(question)
        case .claude: try await claude(question)
        case .gemini: try await gemini(question)
        }
    }

    private func object(_ text: String?) throws -> JSONValue {
        guard let text, let value = JSONValue.object(in: text) else { throw QuodError("\(provider.title) didn't answer in the form asked for.") }
        return value
    }

    // MARK: Claude, by its API or through Claude Code

    static func claudeContent(_ question: Question, caching: Bool) -> JSONValue {
        var blocks: [JSONValue] = []
        if !question.document.isEmpty {
            var block: [String: JSONValue] = ["type": .string("text"), "text": .string(question.document)]
            if caching { block["cache_control"] = .object(["type": .string("ephemeral")]) }
            blocks.append(.object(block))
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

    private func claudeCode(_ question: Question) async throws -> (JSONValue, String) {
        guard let tool = Subprocess.find("claude") else { throw QuodError("Claude Code isn't installed. Choose another model in Settings.") }
        let line = JSONValue.object(["type": .string("user"), "message": .object(["role": .string("user"), "content": Self.claudeContent(question, caching: false)])])
        // No tools, settings, servers or saved session: it only answers this question.
        let output = try await Subprocess.run(tool, [
            "-p", "--model", model] + (effort.isEmpty ? [] : ["--effort", effort]) + ["--tools", "", "--strict-mcp-config", "--setting-sources", "",
            "--no-session-persistence", "--disable-slash-commands", "--system-prompt", question.system,
            "--json-schema", String(decoding: try question.schema.data(), as: UTF8.self),
            "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        ], environment: Subprocess.environment(), directory: FileManager.default.temporaryDirectory, input: try line.data() + Data("\n".utf8), timeout: 300)
        if output.timedOut { throw QuodError("Claude Code didn't answer within five minutes.") }
        let events = output.out.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONValue.parse(Data($0)) }
        guard let result = events.last(where: { $0["type"]?.stringValue == "result" }) else {
            throw QuodError("Claude Code stopped without an answer. " + String(decoding: output.err, as: UTF8.self).prefix(300))
        }
        if result["is_error"]?.boolValue == true { throw QuodError("Claude Code: " + (result["result"]?.stringValue ?? "it reported an error.")) }
        let named = events.first { $0["subtype"]?.stringValue == "init" }?["model"]?.stringValue ?? model
        if let answer = result["structured_output"], answer.objectValue != nil { return (answer, named) }
        return (try object(result["result"]?.stringValue), named)
    }

    static func claudeRequest(_ question: Question, model: String, effort: String) -> JSONValue {
        var output: [String: JSONValue] = ["format": .object(["type": .string("json_schema"), "schema": question.schema])]
        if !effort.isEmpty { output["effort"] = .string(effort) }
        return .object([
            "model": .string(model), "max_tokens": .number(16_000), "system": .string(question.system),
            "messages": .array([.object(["role": .string("user"), "content": claudeContent(question, caching: true)])]),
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
        case "schema_enforcement_failed": throw QuodError("Claude's answer didn't fit the form asked for. Try again.")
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
        guard let tool = Subprocess.find("codex") else { throw QuodError("Codex isn't installed. Choose another model in Settings.") }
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
        if output.timedOut { throw QuodError("Codex didn't answer within five minutes.") }
        guard let answer = try? String(contentsOf: box.appending(path: "answer.json"), encoding: .utf8) else {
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
