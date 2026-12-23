import Foundation

/// A model to choose, with the thinking levels it takes, lowest first.
public struct ModelChoice: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var levels: [String]

    public init(id: String, name: String, levels: [String]) { (self.id, self.name, self.levels) = (id, name, levels) }
}

/// The models each provider offers this account, asked of the provider itself.
public enum ModelCatalog {
    public static func choices(for provider: ModelProvider) async throws -> [ModelChoice] {
        let found = switch provider {
        case .codex: codex(try await output("codex", ["debug", "models"]))
        case .claudeCode: claudeCode(try await output("claude", ["-p", "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence",
                                                                "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"],
                                                      input: #"{"type":"control_request","request_id":"1","request":{"subtype":"initialize"}}"# + "\n"))
        case .claude: claude(try await list("https://api.anthropic.com/v1/models?limit=1000", ["x-api-key": try key(provider), "anthropic-version": "2026-10-21"]))
        case .gemini: gemini(try await list("https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000", ["x-goog-api-key": try key(provider)]))
        }
        if found.isEmpty { throw QuodError("\(provider.title) listed no models.") }
        remember(found, for: provider)
        return found
    }

    private static func levelsKey(_ provider: ModelProvider) -> String { "model.\(provider.rawValue).levels" }

    static func remember(_ choices: [ModelChoice], for provider: ModelProvider, in defaults: UserDefaults = .standard) {
        defaults.set(Dictionary(choices.map { ($0.id, $0.levels) }, uniquingKeysWith: { first, _ in first }), forKey: levelsKey(provider))
    }

    /// The thinking levels a model takes, as its provider last listed them, and the usual ones before it has been asked.
    /// Empty when the model's thinking can't be set.
    public static func levels(of model: String, from provider: ModelProvider, in defaults: UserDefaults = .standard) -> [String] {
        (defaults.dictionary(forKey: levelsKey(provider)) as? [String: [String]])?[model] ?? ModelProvider.standardLevels(for: provider)
    }

    private static func key(_ provider: ModelProvider) throws -> String {
        guard let key = Keys.read(provider) else { throw QuodError("Add your key to see its models.") }
        return key
    }

    private static func output(_ name: String, _ arguments: [String], input: String? = nil) async throws -> Data {
        guard let tool = Subprocess.find(name) else { throw QuodError("This tool isn't installed on your Mac.") }
        let result = try await Subprocess.run(tool, arguments, environment: Subprocess.environment(keeping: ["CODEX_HOME"]), directory: FileManager.default.temporaryDirectory,
                                              input: input.map { Data($0.utf8) }, timeout: 30)
        return result.out
    }

    private static func list(_ address: String, _ headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 20)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw QuodError("The model list was refused (\(status)). " + ((try? JSONValue.parse(data))?["error"]?["message"]?.stringValue ?? ""))
        }
        return data
    }

    // MARK: What each of them answers

    static func codex(_ data: Data) -> [ModelChoice] {
        ((try? JSONValue.parse(data))?["models"]?.arrayValue ?? []).compactMap { model in
            guard let id = model["slug"]?.text, model["visibility"]?.stringValue == "list",
                  model["input_modalities"]?.arrayValue?.contains(where: { $0.stringValue == "image" }) ?? true else { return nil }
            return ModelChoice(id: id, name: model["display_name"]?.text ?? id, levels: (model["supported_reasoning_levels"]?.arrayValue ?? []).compactMap { $0["effort"]?.text })
        }
    }

    static func claudeCode(_ data: Data) -> [ModelChoice] {
        let events = data.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONValue.parse(Data($0)) }
        let models = events.first { $0["type"]?.stringValue == "control_response" }?["response"]?["response"]?["models"]?.arrayValue ?? []
        var seen = Set<String>()
        // "Default" stands for one of the others, so it isn't listed: the model's own name is.
        return models.filter { $0["value"]?.stringValue != "default" }.compactMap { model in
            guard let id = model["resolvedModel"]?.text ?? model["value"]?.text, seen.insert(id).inserted else { return nil }
            return ModelChoice(id: id, name: model["displayName"]?.text ?? id, levels: (model["supportedEffortLevels"]?.arrayValue ?? []).compactMap(\.text))
        }
    }

    static func claude(_ data: Data) -> [ModelChoice] {
        ((try? JSONValue.parse(data))?["data"]?.arrayValue ?? []).compactMap { model in
            guard let id = model["id"]?.text, model["capabilities"]?["image_input"]?["supported"]?.boolValue ?? true else { return nil }
            let effort = model["capabilities"]?["effort"]
            return ModelChoice(id: id, name: model["display_name"]?.text ?? id, levels: ["low", "medium", "high", "xhigh", "max"].filter { effort?[$0]?["supported"]?.boolValue == true })
        }
    }

    /// Google's list says whether a model thinks, but not at which levels; those are from its guide to thinking.
    static func gemini(_ data: Data) -> [ModelChoice] {
        let other = ["image", "banana", "tts", "audio", "live", "embedding", "robotics", "computer-use", "transcribe"]
        return ((try? JSONValue.parse(data))?["models"]?.arrayValue ?? []).compactMap { model in
            guard let id = model["name"]?.text.map({ $0.replacingOccurrences(of: "models/", with: "") }), id.hasPrefix("gemini"), !other.contains(where: id.contains),
                  model["supportedGenerationMethods"]?.arrayValue?.contains(where: { $0.stringValue == "generateContent" }) == true else { return nil }
            let deep = ["neon", "helium", "hydrogen"].contains(where: id.contains)
            // Models before Gemini 3 refuse a level.
            let levels = model["thinking"]?.boolValue != true || id.hasPrefix("gemini-2") || id.hasPrefix("gemini-1") ? [] : ["low", "medium", "high"] + (deep ? ["xhigh"] : [])
            return ModelChoice(id: id, name: model["displayName"]?.text ?? id, levels: levels)
        }
    }
}
