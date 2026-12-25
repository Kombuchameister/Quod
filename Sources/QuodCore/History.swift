import Foundation

public enum HistoryPayload: Sendable, Codable {
    case check(Report)
    case plot(PlotReport)
}

public struct HistoryEntry: Sendable, Hashable, Identifiable, Codable {
    public enum Kind: String, Sendable, Codable {
        case check
        case plot
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var paperTitle: String?
    public var page: Int?
    public var verdict: Verdict?
    public var plotKind: PlotKind?
    public var summary: String
    public var model: String
    public var effort: String
    public var thumbnailFile: String?
    public var plotImageFile: String?

    public init(
        id: UUID,
        date: Date,
        kind: Kind,
        paperTitle: String?,
        page: Int?,
        verdict: Verdict?,
        plotKind: PlotKind?,
        summary: String,
        model: String,
        effort: String,
        thumbnailFile: String?,
        plotImageFile: String?
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.paperTitle = paperTitle
        self.page = page
        self.verdict = verdict
        self.plotKind = plotKind
        self.summary = summary
        self.model = model
        self.effort = effort
        self.thumbnailFile = thumbnailFile
        self.plotImageFile = plotImageFile
    }

    public var title: String {
        switch kind {
        case .check: verdict?.title ?? "Check"
        case .plot: plotKind?.title ?? "Plot"
        }
    }

    public var sourceDescription: String {
        guard let paper = paperTitle, !paper.isEmpty else { return "Without the paper" }
        return page.map { "\(paper), page \($0)" } ?? paper
    }

    public var shortSource: String {
        guard let paper = paperTitle, !paper.isEmpty else { return "Selection" }
        let shortened = Self.middleTruncate(paper, limit: 28)
        return page.map { "\(shortened), p. \($0)" } ?? shortened
    }

    private static func middleTruncate(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 5 else { return text }
        let head = (limit - 1) / 2
        let tail = limit - 1 - head
        return "\(text.prefix(head))…\(text.suffix(tail))"
    }
}

public struct HistoryStore: Sendable {
    public static var defaultDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return support.appending(path: "Quod/history")
    }

    public let directory: URL
    public let limit: Int

    public init(directory: URL = Self.defaultDirectory, limit: Int = 100) {
        self.directory = directory
        self.limit = max(1, limit)
    }

    private var indexURL: URL { directory.appending(path: "index.json") }
    private func payloadURL(for id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }
    private func thumbName(for id: UUID) -> String { "\(id.uuidString)-thumb.png" }
    private func plotName(for id: UUID) -> String { "\(id.uuidString)-plot.png" }

    public func entries() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: indexURL),
              let items = try? Self.decoder.decode([HistoryEntry].self, from: data) else {
            return []
        }
        return items
    }

    @discardableResult
    public func save(report: Report, thumbnail: Data?, id: UUID = UUID(), date: Date = Date()) -> HistoryEntry {
        ensureDirectory()
        var list = entries()
        let existing = list.first { $0.id == id }
        let thumbFile = writeThumbnail(thumbnail, id: id, fallback: existing?.thumbnailFile)
        let entry = HistoryEntry(
            id: id,
            date: existing?.date ?? Self.rounded(date),
            kind: .check,
            paperTitle: report.paperTitle,
            page: report.page,
            verdict: report.overall,
            plotKind: nil,
            summary: Self.summarize(report),
            model: report.plan.model,
            effort: report.effort,
            thumbnailFile: thumbFile,
            plotImageFile: nil
        )
        writePayload(.check(report), id: id)
        upsert(entry, into: &list)
        return entry
    }

    @discardableResult
    public func save(plot: PlotReport, thumbnail: Data?, id: UUID = UUID(), date: Date = Date()) -> HistoryEntry {
        ensureDirectory()
        var list = entries()
        let existing = list.first { $0.id == id }
        let thumbFile = writeThumbnail(thumbnail, id: id, fallback: existing?.thumbnailFile)
        var plotFile: String?
        if !plot.image.isEmpty {
            let name = plotName(for: id)
            do {
                try plot.image.write(to: directory.appending(path: name), options: .atomic)
                plotFile = name
            } catch {
                NSLog("Quod: failed to write plot image: %@", error.localizedDescription)
                plotFile = existing?.plotImageFile
            }
        } else {
            plotFile = existing?.plotImageFile
        }
        let entry = HistoryEntry(
            id: id,
            date: existing?.date ?? Self.rounded(date),
            kind: .plot,
            paperTitle: plot.paperTitle,
            page: plot.page,
            verdict: nil,
            plotKind: plot.plan.kind,
            summary: Self.summarize(plot),
            model: plot.plan.model,
            effort: plot.effort,
            thumbnailFile: thumbFile,
            plotImageFile: plotFile
        )
        writePayload(.plot(plot), id: id)
        upsert(entry, into: &list)
        return entry
    }

    public func load(_ entry: HistoryEntry) -> (payload: HistoryPayload, thumbnail: Data?)? {
        guard let data = try? Data(contentsOf: payloadURL(for: entry.id)),
              let payload = try? Self.decoder.decode(HistoryPayload.self, from: data) else {
            return nil
        }
        let thumb = thumbnailURL(for: entry).flatMap { try? Data(contentsOf: $0) }
        return (payload, thumb)
    }

    public func thumbnailURL(for entry: HistoryEntry) -> URL? {
        guard let file = entry.thumbnailFile else { return nil }
        let url = directory.appending(path: file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func plotImageURL(for entry: HistoryEntry) -> URL? {
        guard let file = entry.plotImageFile else { return nil }
        let url = directory.appending(path: file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func delete(id: UUID) {
        var list = entries()
        let removed = list.filter { $0.id == id }
        list.removeAll { $0.id == id }
        for entry in removed {
            removeFiles(for: entry)
        }
        if removed.isEmpty {
            removeFiles(id: id, thumbnailFile: thumbName(for: id), plotImageFile: plotName(for: id))
        }
        writeIndex(list)
    }

    /// Removes every file of the history, whether or not the index can be read or names it. Throws if some could not be removed;
    /// what can still be opened then stays in the list.
    public func clear() throws {
        var left = 0
        for file in try ownFiles() {
            do { try FileManager.default.removeItem(at: file) } catch {
                NSLog("Quod: failed to remove a history file: %@", error.localizedDescription)
                left += 1
            }
        }
        guard left > 0 else { return }
        writeIndex(entries().filter { FileManager.default.fileExists(atPath: payloadURL(for: $0.id).path) })
        throw QuodError("\(left) \(left == 1 ? "file" : "files") of the history could not be removed from \(directory.path).")
    }

    /// Whether there are saved results, even if the index does not name them.
    public var hasResults: Bool { (try? ownFiles())?.contains { $0.lastPathComponent != indexURL.lastPathComponent } ?? false }

    /// The files in the folder that the history wrote, told by their names. Anything else there is left alone.
    private func ownFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { file in
            let name = file.lastPathComponent
            return name == indexURL.lastPathComponent
                || UUID(uuidString: String(name.prefix(36))) != nil && [".json", "-thumb.png", "-plot.png"].contains(String(name.dropFirst(36)))
        }
    }

    // MARK: Internals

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

    private func ensureDirectory() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func writeThumbnail(_ data: Data?, id: UUID, fallback: String?) -> String? {
        guard let data, !data.isEmpty else { return fallback }
        let name = thumbName(for: id)
        do {
            try data.write(to: directory.appending(path: name), options: .atomic)
            return name
        } catch {
            NSLog("Quod: failed to write history thumbnail: %@", error.localizedDescription)
            return fallback
        }
    }

    private func writePayload(_ payload: HistoryPayload, id: UUID) {
        do {
            let data = try Self.encoder.encode(payload)
            try data.write(to: payloadURL(for: id), options: .atomic)
        } catch {
            NSLog("Quod: failed to write history payload: %@", error.localizedDescription)
        }
    }

    private func upsert(_ entry: HistoryEntry, into list: inout [HistoryEntry]) {
        if let index = list.firstIndex(where: { $0.id == entry.id }) {
            list[index] = entry
        } else {
            list.insert(entry, at: 0)
            if list.count > limit {
                let pruned = list.suffix(from: limit)
                for old in pruned {
                    removeFiles(for: old)
                }
                list = Array(list.prefix(limit))
            }
        }
        writeIndex(list)
    }

    private func writeIndex(_ list: [HistoryEntry]) {
        do {
            let data = try Self.encoder.encode(list)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            NSLog("Quod: failed to write history index: %@", error.localizedDescription)
        }
    }

    private func removeFiles(for entry: HistoryEntry) {
        removeFiles(id: entry.id, thumbnailFile: entry.thumbnailFile, plotImageFile: entry.plotImageFile)
    }

    private func removeFiles(id: UUID, thumbnailFile: String?, plotImageFile: String?) {
        let fm = FileManager.default
        try? fm.removeItem(at: payloadURL(for: id))
        if let thumbnailFile { try? fm.removeItem(at: directory.appending(path: thumbnailFile)) }
        if let plotImageFile { try? fm.removeItem(at: directory.appending(path: plotImageFile)) }
    }

    private static func summarize(_ report: Report) -> String {
        let raw = report.plan.latex.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? report.plan.defines
        return clip(raw)
    }

    private static func summarize(_ plot: PlotReport) -> String {
        let raw = !plot.plan.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? plot.plan.reason
            : (plot.plan.latex.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "")
        return clip(raw)
    }

    private static func clip(_ text: String, maxLength: Int = 140) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength - 1)) + "…"
    }
}
