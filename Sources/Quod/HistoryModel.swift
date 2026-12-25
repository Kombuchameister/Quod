import AppKit
import QuodCore

/// Holds persisted scan/plot history entries and a small in-memory cache of recent selections for "Read Again".
@MainActor
final class HistoryModel: ObservableObject {
    @Published private(set) var entries: [HistoryEntry]

    private let store: HistoryStore
    private var selectionCache: [UUID: Selection] = [:]
    private var selectionOrder: [UUID] = []
    private let maxCachedSelections = 10

    init(store: HistoryStore = HistoryStore()) {
        self.store = store
        self.entries = store.entries()
    }

    @discardableResult
    func record(_ report: Report, thumbnail: CGImage?, selection: Selection?) -> UUID {
        let id = UUID()
        let entry = store.save(report: report, thumbnail: thumbnail.flatMap { Pictures.png($0) }, id: id)
        cacheSelection(selection, for: id)
        entries.insert(entry, at: 0)
        if entries.count > store.limit {
            let dropped = entries.suffix(from: store.limit).map(\.id)
            for oldID in dropped { selectionCache.removeValue(forKey: oldID) }
            selectionOrder.removeAll { dropped.contains($0) }
            entries = Array(entries.prefix(store.limit))
        }
        return id
    }

    /// Replaces a result together with the selection it was made from, so that Read Again asks about the right paper.
    func update(_ id: UUID, report: Report, selection: Selection?) {
        let entry = store.save(report: report, thumbnail: nil, id: id)
        cacheSelection(selection, for: id)
        replaceOrInsert(entry)
    }

    @discardableResult
    func record(_ report: PlotReport, thumbnail: CGImage?, selection: Selection?) -> UUID {
        let id = UUID()
        let entry = store.save(plot: report, thumbnail: thumbnail.flatMap { Pictures.png($0) }, id: id)
        cacheSelection(selection, for: id)
        entries.insert(entry, at: 0)
        if entries.count > store.limit {
            let dropped = entries.suffix(from: store.limit).map(\.id)
            for oldID in dropped { selectionCache.removeValue(forKey: oldID) }
            selectionOrder.removeAll { dropped.contains($0) }
            entries = Array(entries.prefix(store.limit))
        }
        return id
    }

    func update(_ id: UUID, plot: PlotReport, selection: Selection?) {
        let entry = store.save(plot: plot, thumbnail: nil, id: id)
        cacheSelection(selection, for: id)
        replaceOrInsert(entry)
    }

    func load(_ entry: HistoryEntry) -> (payload: HistoryPayload, thumbnail: CGImage?, selection: Selection?)? {
        guard let loaded = store.load(entry) else { return nil }
        let image = loaded.thumbnail.flatMap(Pictures.cgImage(from:))
        return (loaded.payload, image, selectionCache[entry.id])
    }

    func thumbnailImage(for entry: HistoryEntry) -> NSImage? {
        store.thumbnailURL(for: entry).flatMap { NSImage(contentsOf: $0) }
    }

    func plotPreviewImage(for entry: HistoryEntry) -> NSImage? {
        store.plotImageURL(for: entry).flatMap { NSImage(contentsOf: $0) }
    }

    func delete(_ id: UUID) {
        store.delete(id: id)
        entries.removeAll { $0.id == id }
        selectionCache.removeValue(forKey: id)
        selectionOrder.removeAll { $0 == id }
    }

    /// Whether there is anything to clear. Results can be there without entries, if the index could not be read.
    var canClear: Bool { !entries.isEmpty || store.hasResults }

    /// Removes everything, and returns what went wrong if some of it is still there.
    func clear() -> String? {
        var problem: String?
        do { try store.clear() } catch { problem = error.localizedDescription }
        entries = store.entries()
        selectionCache.removeAll()
        selectionOrder.removeAll()
        return problem
    }

    private func replaceOrInsert(_ entry: HistoryEntry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            entries.insert(entry, at: 0)
        }
    }

    private func cacheSelection(_ selection: Selection?, for id: UUID) {
        selectionCache[id] = selection
        selectionOrder.removeAll { $0 == id }
        guard selection != nil else { return }
        selectionOrder.insert(id, at: 0)
        while selectionOrder.count > maxCachedSelections {
            let evicted = selectionOrder.removeLast()
            selectionCache.removeValue(forKey: evicted)
        }
    }
}
