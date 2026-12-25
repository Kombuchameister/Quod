import AppKit
import QuodCore

/// The check being shown: from the selection to its result, and what the user changes in it.
@MainActor
final class CheckModel: ObservableObject {
    enum Phase { case idle, working(String), done, failed(String) }

    @Published var phase = Phase.idle
    @Published var thumbnail: CGImage?
    @Published var report: Report?
    /// Set once something was edited, until Wolfram has checked it again.
    @Published var isEdited = false
    /// Why the last refine or PDF attach failed; the old result stays.
    @Published var refineProblem = ""
    private var task: Task<Void, Never>?
    private(set) var selection: Selection?
    private var sourceKey: String?
    /// The window the selection was made in, to read it again once an attached PDF is removed.
    private var window: WindowInfo?
    /// Whether it came from the clipboard, so that `window` was only in front then and need not be where it was copied from.
    private var isCopied = false
    /// The selection as it was before a PDF was attached to this result alone, which is not remembered for a window.
    private var withoutPDF: Selection?
    private let history: HistoryModel?
    private let glossary: GlossaryModel?
    private var activeHistoryID: UUID?
    private var cachedPreviewPaper: (key: String, paper: Paper)?
    let finder: PaperFinder
    private let outside: Outside

    init(history: HistoryModel? = nil, glossary: GlossaryModel? = nil, finder: PaperFinder = PaperFinder(), outside: Outside = Outside()) {
        self.history = history
        self.glossary = glossary
        self.outside = outside
        self.finder = finder
    }

    var isWorking: Bool { if case .working = phase { return true }; return false }
    var canReadAgain: Bool { selection != nil }
    /// Until what was edited has been checked again, the plan and the results do not belong together, so they are not given out as one.
    var canExport: Bool { report != nil && !isEdited }
    var canAttachPDF: Bool { selection != nil }
    var canDetachPDF: Bool { selection != nil && (withoutPDF != nil || sourceKey != nil) && report?.contextStatus == .attachedPDF }

    /// Paper instance suitable for rendering `Page N` quote preview popovers (even for reopened history items).
    var previewPaper: Paper? {
        if let paper = selection?.paper, paper.hasPictures { return paper }
        guard let key = report?.paperKey, key.hasPrefix("/") else { return nil }
        if let cached = cachedPreviewPaper, cached.key == key { return cached.paper }
        guard FileManager.default.isReadableFile(atPath: key), let loaded = Paper(file: URL(fileURLWithPath: key)) else { return nil }
        cachedPreviewPaper = (key, loaded)
        return loaded
    }

    func makePinnedCopy() -> CheckModel {
        let copy = CheckModel(history: history, glossary: glossary, finder: finder, outside: outside)
        copy.phase = phase
        copy.thumbnail = thumbnail
        copy.report = report
        copy.isEdited = isEdited
        copy.refineProblem = refineProblem
        copy.selection = selection
        copy.sourceKey = sourceKey
        copy.window = window
        (copy.isCopied, copy.withoutPDF) = (isCopied, withoutPDF)
        // What is changed in the pinned window is kept beside the original, not over it.
        copy.activeHistoryID = nil
        copy.cachedPreviewPaper = cachedPreviewPaper
        return copy
    }

    /// Sends to `provider`, which the user agreed to before the selection was made.
    func check(_ rect: CGRect, with provider: ModelProvider) {
        activeHistoryID = nil
        selection = nil
        sourceKey = nil
        (isCopied, withoutPDF) = (false, nil)
        thumbnail = nil
        run { model in
            let window = WindowInfo.under(rect)
            model.window = window
            async let found = model.outside.paper(model.finder, window)
            let shots = try await model.outside.images(rect, window)
            // A check that was replaced by another meanwhile sends nothing and leaves what the new one shows alone.
            try Task.checkCancellation()
            model.thumbnail = shots.selection
            model.phase = .working("Reading the paper…")
            let paper = await found
            try Task.checkCancellation()
            model.sourceKey = paper.sourceKey
            let selection = Selection(image: shots.selection, window: shots.window, paper: paper.paper,
                                      paperNote: paper.note, contextStatus: paper.status)
            model.selection = selection
            let report = try await model.ask(selection, provider)
            try Task.checkCancellation()
            model.report = report
            model.recordGlossary(for: report)
            model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: selection)
        }
    }

    /// Checks an equation image or LaTeX/text currently on the clipboard, with the paper in the frontmost window if it is the one copied from.
    func checkClipboard(with provider: ModelProvider, from pasteboard: NSPasteboard = .general) {
        let clipImage = NSImage(pasteboard: pasteboard)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let clipText = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clipImage != nil || (clipText?.isEmpty == false) else {
            task?.cancel()
            activeHistoryID = nil
            selection = nil
            thumbnail = nil
            report = nil
            phase = .failed("The clipboard does not contain an image or text to check.")
            return
        }

        activeHistoryID = nil
        selection = nil
        sourceKey = nil
        (isCopied, withoutPDF) = (true, nil)
        thumbnail = clipImage
        cachedPreviewPaper = nil
        run { model in
            let frontWindow = WindowInfo.all.first { $0.pid != getpid() }
            model.window = frontWindow
            let found = try await model.outside.paper(forCopied: clipImage == nil ? clipText : nil, model.finder, frontWindow)
            model.sourceKey = found.sourceKey
            let sel: Selection
            if let clipImage {
                sel = Selection(image: clipImage, window: nil, paper: found.paper, paperNote: found.note, contextStatus: found.status)
            } else {
                sel = Selection(clipboardText: clipText ?? "", paper: found.paper, paperNote: found.note, contextStatus: found.status)
            }
            model.selection = sel
            let report = try await model.ask(sel, provider)
            try Task.checkCancellation()
            model.report = report
            model.recordGlossary(for: report)
            model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: sel)
        }
    }

    /// Asks the model anew about the same selection.
    func again() {
        guard let selection, let provider = outside.agreed() else { return }
        run { model in
            let report = try await model.ask(selection, provider)
            try Task.checkCancellation()
            model.report = report
            model.recordGlossary(for: report)
            model.save(report)
        }
    }

    /// Checks what was edited with the active math engine alone.
    func recheck() {
        guard let report else { return }
        task?.cancel()
        refineProblem = ""
        let stageBackend: ActiveMathBackend = MathBackendPreference.current == .sympy ? .sympy : .wolfram
        phase = .working(Stage.checkingBackend(stageBackend).title)
        task = Task {
            do {
                let fresh = try await Engine(glossary: glossary?.store).recheck(report)
                try Task.checkCancellation()
                self.report = fresh
                recordGlossary(for: fresh)
                save(fresh)
                isEdited = false
                phase = .done
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }

    /// Updates the current check with a natural-language or LaTeX instruction.
    func refine(_ instruction: String) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let current = report, let provider = outside.agreed() else { return }
        task?.cancel()
        refineProblem = ""
        phase = .working("Updating with \(provider.label)…")
        task = Task {
            do {
                let fresh = try await outside.engine(provider, provider.effort, glossary?.store).refine(current, instruction: trimmed, selection: selection) { stage in
                    Task { @MainActor in if self.isWorking { self.phase = .working(stage.title) } }
                }
                try Task.checkCancellation()
                self.report = fresh
                recordGlossary(for: fresh)
                save(fresh)
                isEdited = false
                phase = .done
            } catch {
                if !Task.isCancelled {
                    refineProblem = error.localizedDescription
                    phase = .done
                }
            }
        }
    }

    /// Runs the check again with a PDF of the user's. It is remembered for the window that was read, or else used for this result only.
    func attachPDF(_ url: URL) {
        guard let currentSelection = selection else { return }
        guard let paper = Paper(file: url) else {
            refineProblem = "That file could not be opened as a PDF."
            return
        }
        guard let provider = outside.agreed() else { return }
        var updatedSelection = currentSelection
        updatedSelection.paper = paper
        updatedSelection.paperNote = nil
        updatedSelection.contextStatus = .attachedPDF
        let attached = updatedSelection
        let (finder, key) = (finder, isCopied ? nil : sourceKey)
        readAgain("Reading the attached PDF…", with: provider, withoutPDF: key == nil ? withoutPDF ?? currentSelection : nil) {
            await finder.attach(paper, for: key, fileURL: url)
            return attached
        }
    }

    /// Runs the check again without the attached PDF: as before it, or, if a window's PDF was used, on what the window shows.
    func detachPDF() {
        guard let currentSelection = selection, withoutPDF != nil || sourceKey != nil, let provider = outside.agreed() else { return }
        if let withoutPDF {
            readAgain("Reading the paper…", with: provider) { withoutPDF }
            return
        }
        let (finder, window, outside, key, isCopied) = (finder, window, outside, sourceKey, isCopied)
        readAgain("Reading the paper…", with: provider) {
            await finder.detach(key)
            var found = isCopied ? try await outside.paper(forCopied: currentSelection.clipboardText, finder, window) : await outside.paper(finder, window)
            // The window may show something else by now.
            if !isCopied, found.sourceKey != key {
                found = .init(status: .selectionOnly(reason: "The window now shows something else."), sourceKey: key)
            }
            var fresh = currentSelection
            (fresh.paper, fresh.paperNote, fresh.contextStatus) = (found.paper, found.paper == nil ? nil : found.note, found.status)
            return fresh
        }
    }

    private func readAgain(_ stage: String, with provider: ModelProvider, withoutPDF: Selection? = nil,
                           _ reread: @escaping @Sendable () async throws -> Selection) {
        task?.cancel()
        refineProblem = ""
        phase = .working(stage)
        task = Task {
            do {
                let updatedSelection = try await reread()
                try Task.checkCancellation()
                let fresh = try await ask(updatedSelection, provider)
                try Task.checkCancellation()
                // Together, so that the old result keeps its own paper if this fails.
                (selection, report, self.withoutPDF) = (updatedSelection, fresh, withoutPDF)
                recordGlossary(for: fresh)
                save(fresh)
                isEdited = false
                phase = .done
            } catch {
                if !Task.isCancelled {
                    refineProblem = error.localizedDescription
                    phase = .done
                }
            }
        }
    }

    /// Writes a result over the one in history that it came from, or records it as a new one.
    private func save(_ report: Report) {
        if let id = activeHistoryID {
            history?.update(id, report: report, selection: selection)
        } else {
            activeHistoryID = history?.record(report, thumbnail: thumbnail, selection: selection)
        }
    }

    func show(entryID: UUID, report: Report, thumbnail: CGImage?, selection: Selection?) {
        task?.cancel()
        activeHistoryID = entryID
        self.report = report
        self.thumbnail = thumbnail
        self.selection = selection
        self.sourceKey = nil
        self.window = nil
        (isCopied, withoutPDF) = (false, nil)
        refineProblem = ""
        isEdited = false
        phase = .done
    }

    func cancel() {
        task?.cancel()
        if isWorking { phase = report == nil ? .idle : .done }
    }

    func confirmContext(_ id: String) {
        guard var changed = report,
              let index = changed.plan.context.firstIndex(where: { $0.id == id }) else { return }
        changed.plan.context[index].grounding = .user
        report = changed
        isEdited = true
        recordGlossary(for: changed)
    }

    func edit(_ change: (inout Plan) -> Void) {
        guard var changed = report else { return }
        change(&changed.plan)
        report = changed
        isEdited = true
    }

    private func recordGlossary(for report: Report) {
        guard let key = report.paperKey, let title = report.paperTitle else { return }
        glossary?.record(items: report.plan.context, for: key, paperTitle: title)
    }

    private func ask(_ selection: Selection, _ provider: ModelProvider) async throws -> Report {
        try await outside.engine(provider, provider.effort, glossary?.store).check(selection) { stage in
            Task { @MainActor in if self.isWorking { self.phase = .working(stage.title) } }
        }
    }

    private func run(_ work: @escaping @MainActor (CheckModel) async throws -> Void) {
        task?.cancel()
        (report, isEdited, refineProblem) = (nil, false, "")
        phase = .working("Capturing…")
        task = Task {
            do {
                try Task.checkCancellation()
                try await work(self)
                if !Task.isCancelled { phase = .done }
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }
}
