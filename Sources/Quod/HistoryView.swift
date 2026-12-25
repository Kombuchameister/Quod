import AppKit
import QuodCore
import SwiftUI

struct HistoryView: View {
    @ObservedObject var history: HistoryModel
    let onSelect: (HistoryEntry) -> Void

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case checks = "Checks"
        case plots = "Plots"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var showingClearAlert = false
    @State private var clearProblem: String?

    private var filtered: [HistoryEntry] {
        history.entries.filter { entry in
            switch filter {
            case .all: break
            case .checks: if entry.kind != .check { return false }
            case .plots: if entry.kind != .plot { return false }
            }
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            return entry.title.localizedCaseInsensitiveContains(query)
                || (entry.paperTitle?.localizedCaseInsensitiveContains(query) ?? false)
                || entry.summary.localizedCaseInsensitiveContains(query)
                || entry.model.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if filtered.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filtered) { entry in
                            HistoryRow(
                                entry: entry,
                                preview: previewImage(for: entry),
                                isPlotPreview: entry.kind == .plot && entry.plotImageFile != nil,
                                onOpen: { onSelect(entry) },
                                onDelete: { history.delete(entry.id) }
                            )
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(minWidth: 480, idealWidth: 580, minHeight: 340, idealHeight: 540)
        .alert("Clear all scan and plot history?", isPresented: $showingClearAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { clearProblem = history.clear() }
        } message: {
            Text("This removes all saved checks, plots, and thumbnails from this Mac.")
        }
        .alert("The history was not fully cleared", isPresented: Binding { clearProblem != nil } set: { if !$0 { clearProblem = nil } }) {
            Button("OK") {}
        } message: {
            Text(clearProblem ?? "")
        }
    }

    private var toolbar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 220)

                Spacer()

                Button("Clear") { showingClearAlert = true }
                    .disabled(!history.canClear)
                    .controlSize(.small)
            }
            TextField("Search paper, verdict, formula, or model…", text: $search)
                .textFieldStyle(.roundedBorder)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: history.entries.isEmpty ? "clock" : "magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(history.entries.isEmpty ? "No Scans Yet" : "No Matching Entries")
                .font(.headline)
            Text(history.entries.isEmpty
                 ? "Checks and plots you run will appear here."
                 : "Try a different filter or search term.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func previewImage(for entry: HistoryEntry) -> NSImage? {
        if entry.kind == .plot, let plot = history.plotPreviewImage(for: entry) {
            return plot
        }
        return history.thumbnailImage(for: entry)
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    let preview: NSImage?
    let isPlotPreview: Bool
    let onOpen: () -> Void
    let onDelete: () -> Void

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    @State private var isHovered = false

    private var iconName: String {
        switch entry.kind {
        case .check: entry.verdict?.symbol ?? "checkmark.rectangle"
        case .plot: entry.plotKind?.symbol ?? "chart.xyaxis.line"
        }
    }

    private var iconColor: Color {
        switch entry.kind {
        case .check: entry.verdict?.color ?? .secondary
        case .plot: .accentColor
        }
    }

    private var timestamp: String {
        let now = Date()
        if now.timeIntervalSince(entry.date) < 60 * 60 * 24 * 7 {
            return Self.relative.localizedString(for: entry.date, relativeTo: now)
        }
        return entry.date.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        HStack(spacing: 12) {
            previewBox
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: iconName)
                        .foregroundStyle(iconColor)
                        .font(.callout)
                    Text(entry.title)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(timestamp)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(entry.sourceDescription)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(entry.summary.isEmpty ? ModelProvider.label(entry.model, entry.effort) : entry.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Delete entry")
            .accessibilityLabel("Delete \(entry.title)")
            .opacity(isHovered ? 1 : 0.45)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ? Color.primary.opacity(0.06) : Color.secondary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(isHovered ? 0.14 : 0.06))
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onHover { isHovered = $0 }
        .onTapGesture { onOpen() }
        .contextMenu {
            Button("Open", action: onOpen)
            Divider()
            Button("Delete", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.title), \(entry.sourceDescription), \(timestamp)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onOpen)
        .accessibilityAction(named: "Delete", onDelete)
    }

    private var previewBox: some View {
        ZStack {
            if let preview {
                Image(nsImage: preview)
                    .resizable()
                    .scaledToFit()
                    .padding(isPlotPreview ? 3 : 2)
            } else {
                Image(systemName: iconName)
                    .font(.title3)
                    .foregroundStyle(iconColor.opacity(0.8))
            }
        }
        .frame(width: 76, height: 52)
        .background(isPlotPreview ? Color.white : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
    }
}
