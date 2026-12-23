import Foundation
import QuodCore

/// Observable wrapper over `GlossaryStore` so Paper Memory updates live across the menu bar, Settings, and inspector.
@MainActor
final class GlossaryModel: ObservableObject {
    @Published private(set) var glossaries: [PaperGlossary]
    let store: GlossaryStore

    init(store: GlossaryStore = GlossaryStore()) {
        self.store = store
        self.glossaries = store.allGlossaries()
    }

    var paperCount: Int { glossaries.count }
    var factCount: Int { glossaries.reduce(0) { $0 + $1.entries.count } }

    func record(items: [ContextItem], for paperKey: String, paperTitle: String) {
        store.record(items: items, for: paperKey, paperTitle: paperTitle)
        glossaries = store.allGlossaries()
    }

    func deleteEntry(id: String, paperKey: String) {
        store.deleteEntry(id: id, paperKey: paperKey)
        glossaries = store.allGlossaries()
    }

    func clear(paperKey: String) {
        store.clear(paperKey: paperKey)
        glossaries = store.allGlossaries()
    }

    func clearAll() {
        store.clearAll()
        glossaries = []
    }
}
