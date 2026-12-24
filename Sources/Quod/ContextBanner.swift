import AppKit
import QuodCore
import SwiftUI
import UniformTypeIdentifiers

/// A warning when silent background context retrieval failed or degraded, and a note while an attached PDF stands in for the paper.
struct ContextBanner: View {
    let status: ContextStatus
    let canAttachPDF: Bool
    let isWorking: Bool
    let onAttachPDF: (URL) -> Void
    var onOpenSettings: () -> Void = {}
    var paperName: String? = nil
    /// nil where the window can't be read again, as for a result opened from history.
    var onRemovePDF: (() -> Void)? = nil
    var removeTitle = "Remove and Check Again"

    private var titleAndReason: (title: String, reason: String, icon: String)? {
        switch status {
        case .textOnly(let reason):
            return ("Paper context incomplete (text only)", reason, "doc.text.magnifyingglass")
        case .selectionOnly(let reason):
            return ("Could not read the paper (selection only)", reason, "exclamationmark.triangle.fill")
        case .fullPDF, .textFile, .attachedPDF:
            return nil
        }
    }

    var body: some View {
        if status == .attachedPDF {
            HStack(spacing: 8) {
                Label("Paper: the PDF you attached\(paperName.map { ", " + $0 } ?? "")", systemImage: "paperclip")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(paperName ?? "")
                Spacer(minLength: 0)
                if let onRemovePDF {
                    Button(removeTitle, action: onRemovePDF).controlSize(.small).disabled(isWorking)
                        .help("Forget this PDF for this window and read the window again")
                }
            }
        } else if let info = titleAndReason {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: info.icon)
                        .foregroundStyle(Theme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.title)
                            .font(.callout.weight(.semibold))
                        Text(info.reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    if canAttachPDF {
                        Button("Attach PDF…") { pickPDF() }
                            .controlSize(.small)
                            .disabled(isWorking)
                        Text("or drop a PDF here")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if info.reason.localizedCaseInsensitiveContains("Accessibility") {
                        Spacer(minLength: 0)
                        Button("Open Settings…") { onOpenSettings() }
                            .controlSize(.small)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.amber.opacity(0.35)))
        }
    }

    private func pickPDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        panel.message = "Choose the PDF for this paper."
        if panel.runModal() == .OK, let url = panel.url {
            onAttachPDF(url)
        }
    }
}

/// One-click follow-up prompt chip displayed above `RefineBar`.
struct RefineSuggestion: Identifiable, Hashable {
    var id: String { label }
    let label: String
    let prompt: String
}

/// One-line follow-up prompt bar backed by the current Check or Plot plan.
struct RefineBar: View {
    let placeholder: String
    let isDisabled: Bool
    var suggestions: [RefineSuggestion] = []
    let onSubmit: (String) -> Void
    @State private var text = ""

    private var canSend: Bool { !isDisabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !suggestions.isEmpty, !isDisabled {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(suggestions) { chip in
                            Button { onSubmit(chip.prompt) } label: {
                                Text(chip.label).font(.caption).padding(.horizontal, 9).padding(.vertical, 3)
                                    .background(Theme.card, in: .capsule)
                                    .overlay(Capsule().strokeBorder(Theme.line))
                                    .contentShape(.capsule)
                            }
                            .buttonStyle(.plain)
                            .help(chip.prompt)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            HStack(spacing: 6) {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Follow-up instruction")
                    .disabled(isDisabled)
                    .onSubmit { submit() }
                Button(action: submit) {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(canSend ? Color.white : Color.secondary)
                        .frame(width: 24, height: 24)
                        .background(canSend ? Color.accentColor : Theme.card, in: .rect(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help("Update with a follow-up instruction")
                .accessibilityLabel("Send refinement")
            }
            .padding(.leading, 11).padding(.trailing, 5).padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isDisabled else { return }
        text = ""
        onSubmit(trimmed)
    }
}

/// Extracts a local `.pdf` file URL from drag-and-drop providers.
func pdfURL(from providers: [NSItemProvider], completion: @escaping @MainActor (URL?) -> Void) -> Bool {
    guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
        return false
    }
    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
        let url: URL?
        if let data = item as? Data {
            url = URL(dataRepresentation: data, relativeTo: nil)
        } else if let direct = item as? URL {
            url = direct
        } else if let string = item as? String {
            url = URL(string: string)
        } else {
            url = nil
        }
        let pdf = url.flatMap { $0.pathExtension.lowercased() == "pdf" ? $0 : nil }
        Task { @MainActor in completion(pdf) }
    }
    return true
}
