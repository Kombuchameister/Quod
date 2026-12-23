import AppKit
import QuodCore
import SwiftUI

struct GlossaryView: View {
    @ObservedObject var glossary: GlossaryModel
    var onDone: (() -> Void)? = nil

    @State private var search = ""
    @State private var showingClearAllAlert = false

    private var filtered: [PaperGlossary] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return glossary.glossaries }
        return glossary.glossaries.compactMap { paper in
            if paper.paperTitle.localizedCaseInsensitiveContains(query) || paper.paperKey.localizedCaseInsensitiveContains(query) {
                return paper
            }
            let matching = paper.entries.filter { entry in
                entry.symbol.localizedCaseInsensitiveContains(query)
                    || entry.latex.localizedCaseInsensitiveContains(query)
                    || entry.wolfram.localizedCaseInsensitiveContains(query)
                    || entry.code.localizedCaseInsensitiveContains(query)
                    || entry.quote.localizedCaseInsensitiveContains(query)
                    || entry.kind.rawValue.localizedCaseInsensitiveContains(query)
            }
            guard !matching.isEmpty else { return nil }
            var copy = paper
            copy.entries = matching
            return copy
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if filtered.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(filtered, id: \.paperKey) { paper in
                            paperSection(paper)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(minWidth: 520, idealWidth: 580, minHeight: 400, idealHeight: 500)
        .alert("Clear all paper memory?", isPresented: $showingClearAllAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) {
                glossary.clearAll()
            }
        } message: {
            Text("This removes all remembered definitions, domains, and relations across every paper.")
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Paper Memory")
                        .font(.headline)
                    Text(glossary.factCount == 0
                         ? "No remembered facts"
                         : "\(glossary.factCount) fact\(glossary.factCount == 1 ? "" : "s") across \(glossary.paperCount) paper\(glossary.paperCount == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reveal File") {
                    NSWorkspace.shared.activateFileViewerSelecting([glossary.store.fileURL])
                }
                .disabled(!FileManager.default.fileExists(atPath: glossary.store.fileURL.path))
                Button("Clear All") { showingClearAllAlert = true }
                    .disabled(glossary.glossaries.isEmpty)
                if let onDone {
                    Button("Done", action: onDone)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.small)
            TextField("Filter by paper, symbol, Wolfram code, or quote…", text: $search)
                .textFieldStyle(.roundedBorder)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func paperSection(_ paper: PaperGlossary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(paper.paperTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(paper.entries.count) fact\(paper.entries.count == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .help(paper.paperKey)
                Spacer()
                Button("Clear") {
                    glossary.clear(paperKey: paper.paperKey)
                }
                .controlSize(.mini)
            }
            VStack(spacing: 6) {
                ForEach(paper.entries) { entry in
                    entryRow(entry, paperKey: paper.paperKey)
                }
            }
        }
    }

    private func entryRow(_ entry: GlossaryEntry, paperKey: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.kind.rawValue.capitalized)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: .capsule)
                FormulaView(tex: entry.latex.isEmpty ? entry.code : entry.latex, size: 13)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                GroundingBadge(grounding: entry.grounding)
                Button {
                    glossary.deleteEntry(id: entry.id, paperKey: paperKey)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Delete remembered fact")
                .accessibilityLabel("Delete \(entry.symbol.isEmpty ? entry.code : entry.symbol)")
            }
            Text(entry.code)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !entry.quote.isEmpty {
                Text("“\(entry.quote.replacingOccurrences(of: "\n", with: " "))”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: glossary.glossaries.isEmpty ? "books.vertical" : "magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(glossary.glossaries.isEmpty ? "No Remembered Facts" : "No Matching Facts")
                .font(.headline)
            Text(glossary.glossaries.isEmpty
                 ? "Grounded and user-confirmed definitions, domains, and relations will appear here."
                 : "Try a different search term.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
