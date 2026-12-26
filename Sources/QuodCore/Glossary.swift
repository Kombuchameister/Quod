import Foundation

public struct GlossaryEntry: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    public var kind: ContextItem.Kind
    public var latex: String
    public var symbol: String
    public var parameters: [String]
    public var wolfram: String
    public var quote: String
    public var grounding: Grounding
    public var updatedAt: Date

    public init(
        id: String,
        kind: ContextItem.Kind,
        latex: String,
        symbol: String = "",
        parameters: [String] = [],
        wolfram: String,
        quote: String = "",
        grounding: Grounding,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.latex = latex
        self.symbol = symbol
        self.parameters = parameters
        self.wolfram = wolfram
        self.quote = quote
        self.grounding = grounding
        self.updatedAt = updatedAt
    }

    public var code: String {
        kind == .definition ? ContextItem.definition(of: symbol, parameters: parameters, as: wolfram) : wolfram
    }
}

public struct PaperGlossary: Sendable, Codable {
    public var paperKey: String
    public var paperTitle: String
    public var entries: [GlossaryEntry]
    public var updatedAt: Date

    public init(paperKey: String, paperTitle: String, entries: [GlossaryEntry], updatedAt: Date = Date()) {
        self.paperKey = paperKey
        self.paperTitle = paperTitle
        self.entries = entries
        self.updatedAt = updatedAt
    }
}

/// Persists grounded (`.paper`) and user-confirmed (`.user`) definitions, domains, and relations per paper.
public struct GlossaryStore: Sendable {
    public static var defaultFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return support.appending(path: "Quod/glossary.json")
    }

    public let fileURL: URL
    public let maxPapers: Int
    public let maxEntriesPerPaper: Int

    public init(fileURL: URL = Self.defaultFileURL, maxPapers: Int = 50, maxEntriesPerPaper: Int = 40) {
        self.fileURL = fileURL
        self.maxPapers = max(1, maxPapers)
        self.maxEntriesPerPaper = max(1, maxEntriesPerPaper)
    }

    public func allGlossaries() -> [PaperGlossary] {
        guard let data = try? Data(contentsOf: fileURL),
              let glossaries = try? Self.decoder.decode([PaperGlossary].self, from: data) else {
            return []
        }
        return glossaries
    }

    public func entries(for paperKey: String) -> [GlossaryEntry] {
        allGlossaries().first { $0.paperKey == paperKey }?.entries ?? []
    }

    /// What was remembered under this paper's key and is safe to use with it, which also means to send along with it. What was found in a
    /// paper has to stand in this one too. What the user confirmed stands in none, so it is used only where the key can mean no other
    /// document. Where the key may, a short quote says nothing either, since it stands in many papers.
    func entries(usableWith paper: Paper) -> [GlossaryEntry] {
        entries(for: paper.key).filter { entry in
            guard paper.isIdentified else { return paper.holds(entry.quote) }
            switch entry.grounding {
            case .user: return true
            case .paper(let page): return paper.page(quoting: entry.quote, hint: page) != nil
            case .screen, .notFound: return false
            }
        }
    }

    public func record(items: [ContextItem], for paperKey: String, paperTitle: String) {
        guard !paperKey.isEmpty else { return }
        let eligible = items.filter { item in
            guard item.isEnabled, !item.isClaim else { return false }
            switch item.grounding {
            case .paper, .user: return true
            case .screen, .notFound: return false
            }
        }
        guard !eligible.isEmpty else { return }

        var glossaries = allGlossaries()
        let now = Self.rounded(Date())
        var existingEntries: [GlossaryEntry] = []
        if let idx = glossaries.firstIndex(where: { $0.paperKey == paperKey }) {
            existingEntries = glossaries[idx].entries
            glossaries.remove(at: idx)
        }

        for item in eligible {
            let key = Self.dedupKey(kind: item.kind, symbol: item.symbol, code: item.code)
            let incoming = GlossaryEntry(
                id: key,
                kind: item.kind,
                latex: item.latex,
                symbol: item.symbol,
                parameters: item.parameters,
                wolfram: item.wolfram,
                quote: item.quote,
                grounding: item.grounding,
                updatedAt: now
            )
            if let existingIndex = existingEntries.firstIndex(where: { $0.id == key }) {
                let current = existingEntries[existingIndex]
                // Never downgrade a user-confirmed entry to a paper-scraped one.
                if current.grounding == .user && incoming.grounding != .user {
                    continue
                }
                existingEntries.remove(at: existingIndex)
            }
            existingEntries.insert(incoming, at: 0)
        }

        if existingEntries.count > maxEntriesPerPaper {
            existingEntries = Array(existingEntries.prefix(maxEntriesPerPaper))
        }
        let updated = PaperGlossary(paperKey: paperKey, paperTitle: paperTitle, entries: existingEntries, updatedAt: now)
        glossaries.insert(updated, at: 0)
        if glossaries.count > maxPapers {
            glossaries = Array(glossaries.prefix(maxPapers))
        }
        write(glossaries)
    }

    public func deleteEntry(id: String, paperKey: String) {
        var glossaries = allGlossaries()
        guard let paperIndex = glossaries.firstIndex(where: { $0.paperKey == paperKey }) else { return }
        glossaries[paperIndex].entries.removeAll { $0.id == id }
        if glossaries[paperIndex].entries.isEmpty {
            glossaries.remove(at: paperIndex)
        }
        write(glossaries)
    }

    public func clear(paperKey: String) {
        let filtered = allGlossaries().filter { $0.paperKey != paperKey }
        write(filtered)
    }

    public func clearAll() {
        write([])
    }

    static func promptBlock(of entries: [GlossaryEntry], forCheck: Bool = true, excludingSelection selectionText: String = "") -> String? {
        let normalizedSelection = plain(selectionText)
        let list = entries.filter { entry in
            guard entry.kind == .definition, !normalizedSelection.isEmpty else { return true }
            return !matchesSelection(entry, normalizedSelection: normalizedSelection)
        }.prefix(25)
        guard !list.isEmpty else { return nil }
        var lines: [String]
        if forCheck {
            lines = [
                "Reference context from earlier selections in this paper (reuse these Wolfram forms and verbatim quotes ONLY where they are background context for the current selection):",
                "IMPORTANT: Do NOT treat an entry below as proof that the selected formula is \"Only a Definition\". If the selection itself states a formula listed below (for example a response function, dispersion relation, or derived expression), IGNORE that entry and still check the selected formula as a claim from governing equations, laws, and assumptions as usual."
            ]
        } else {
            lines = [
                "Reference context from earlier selections in this paper (reuse these Wolfram forms and verbatim quotes where relevant; include only what the current selection needs):"
            ]
        }
        for entry in list {
            var parts: [String] = []
            if entry.kind == .definition, !entry.symbol.isEmpty {
                parts.append("symbol=\(entry.symbol)")
                if !entry.parameters.isEmpty {
                    parts.append("params=[\(entry.parameters.joined(separator: ", "))]")
                }
            }
            parts.append("wolfram=\(entry.wolfram)")
            if !entry.quote.isEmpty {
                let cleaned = entry.quote.replacingOccurrences(of: "\n", with: " ")
                parts.append("quote=\"\(cleaned)\"")
            }
            switch entry.grounding {
            case .paper(let page): parts.append("(page \(page))")
            case .user: parts.append("(user confirmed)")
            case .screen, .notFound: break
            }
            lines.append("- [\(entry.kind.rawValue)] \(parts.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    private static func matchesSelection(_ entry: GlossaryEntry, normalizedSelection: String) -> Bool {
        let quote = plain(entry.quote)
        if quote.count >= 12, normalizedSelection.contains(quote) {
            return true
        }
        let latex = plain(entry.latex)
        if latex.count >= 6, normalizedSelection.contains(latex) {
            return true
        }
        if let equalsIndex = entry.latex.firstIndex(of: "=") {
            let lhs = plain(String(entry.latex[..<equalsIndex]))
            if lhs.count >= 2, normalizedSelection.hasPrefix(lhs) {
                return true
            }
        }
        return false
    }

    private static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    // MARK: Internals

    private static func dedupKey(kind: ContextItem.Kind, symbol: String, code: String) -> String {
        if kind == .definition, !symbol.isEmpty {
            return "definition|\(symbol)"
        }
        return "\(kind.rawValue)|\(code)"
    }

    private static func rounded(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.towardZero))
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func write(_ glossaries: [PaperGlossary]) {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try Self.encoder.encode(glossaries)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Quod: failed to write glossary: %@", error.localizedDescription)
        }
    }
}
