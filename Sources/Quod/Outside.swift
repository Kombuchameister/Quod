import AppKit
import QuodCore

/// What a check or a plot reaches for outside its window: the user's yes, the screen, the paper and the model. Tests put their own in place.
struct Outside: Sendable {
    /// Whom the user agreed to send to, or nil. Asks if they have not said so yet.
    var agreed: @MainActor @Sendable () -> ModelProvider? = { SendingNotice.agreed() }
    var images: @Sendable (CGRect, WindowInfo?) async throws -> (selection: CGImage, window: CGImage?) = { try await Capture.images(of: $0, window: $1) }
    var paper: @Sendable (PaperFinder, WindowInfo?) async -> PaperFinder.Found = { await $0.paper(in: $1) }
    /// Whether to send this document with a formula from the clipboard that was not found in it.
    var sendsPaper: @MainActor @Sendable (Paper) -> Bool = { PaperNotice.show($0) }
    var engine: @Sendable (_ provider: ModelProvider, _ effort: String, GlossaryStore?) -> Engine = { Engine(provider: $0, effort: $1, glossary: $2) }

    /// The document in the frontmost window, for what is on the clipboard. That may have been copied anywhere, so the document is taken
    /// only if the copied text stands in it or the user says that it belongs to it.
    func paper(forCopied text: String?, _ finder: PaperFinder, _ window: WindowInfo?) async throws -> PaperFinder.Found {
        var found = await paper(finder, window)
        try Task.checkCancellation()
        guard let paper = found.paper else {
            (found.note, found.status) = (nil, .selectionOnly(reason: "Read from clipboard without a paper — attach or drop a PDF for paper context."))
            return found
        }
        if let text, paper.holds(text) { return found }
        let isSent = await sendsPaper(paper)
        try Task.checkCancellation()
        if isSent { return found }
        // Without the window's key, so that a PDF attached to this result is not taken for that window's paper later.
        return .init(status: .selectionOnly(reason: "You left out \(paper.title), which is open in the frontmost window. Attach or drop a PDF for paper context."))
    }
}

/// Asks before a document that may have nothing to do with the clipboard is sent along with it.
@MainActor
enum PaperNotice {
    static func alert(for paper: Paper) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Send “\(paper.title)” too?"
        alert.informativeText = "This document is in the frontmost window, but Quod can not tell whether what you copied comes from it. Send it only if it does. Otherwise only what is on the clipboard is sent."
        // Return leaves it out, since what was sent can not be taken back.
        alert.addButton(withTitle: "Leave Out")
        alert.addButton(withTitle: "Send Document")
        return alert
    }

    static func show(_ paper: Paper) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        return alert(for: paper).runModal() == .alertSecondButtonReturn
    }
}
