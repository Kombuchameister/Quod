import AppKit
import QuodCore
import SwiftUI

/// Popover showing a rendered PDF page with the matched grounding quote highlighted.
struct PagePreviewPopover: View {
    let paper: Paper
    let page: Int
    let quote: String

    @State private var preview: NSImage?
    @State private var loaded = false

    private var localFileURL: URL? {
        guard paper.key.hasPrefix("/"),
              FileManager.default.isReadableFile(atPath: paper.key) else { return nil }
        return URL(fileURLWithPath: paper.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Page \(page)")
                        .font(.headline)
                    Text(paper.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if let fileURL = localFileURL {
                    Button("Open PDF") {
                        NSWorkspace.shared.open(fileURL)
                    }
                    .controlSize(.small)
                }
            }
            Divider()
            Group {
                if let preview {
                    ScrollView([.vertical, .horizontal]) {
                        Image(nsImage: preview)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 356)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
                    }
                } else if loaded {
                    Text("Could not render page \(page).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Rendering page \(page)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !quote.isEmpty {
                Divider()
                Text("“\(quote.replacingOccurrences(of: "\n", with: " "))”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(width: 380, height: 480)
        .task {
            let targetPaper = paper
            let targetPage = page
            let targetQuote = quote
            let rendered = await Task.detached(priority: .userInitiated) {
                targetPaper.previewImage(ofPage: targetPage, highlighting: targetQuote)
            }.value
            preview = rendered
            loaded = true
        }
    }
}
