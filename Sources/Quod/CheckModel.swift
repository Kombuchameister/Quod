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
    private var selection: Selection?
    private var sourceKey: String?
    private let history: HistoryModel?
    private let glossary: GlossaryModel?
    private var activeHistoryID: UUID?
    private var cachedPreviewPaper: (key: String, paper: Paper)?
    let finder: PaperFinder

    init(history: HistoryModel? = nil, glossary: GlossaryModel? = nil, finder: PaperFinder = PaperFinder()) {
        self.history = history
        self.glossary = glossary
        self.finder = finder
    }

    var isWorking: Bool { if case .working = phase { return true }; return false }
    var canReadAgain: Bool { selection != nil }
    var canAttachPDF: Bool { selection != nil }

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
        let copy = CheckModel(history: history, glossary: glossary, finder: finder)
        copy.phase = phase
        copy.thumbnail = thumbnail
        copy.report = report
        copy.isEdited = isEdited
        copy.refineProblem = refineProblem
        copy.selection = selection
        copy.sourceKey = sourceKey
        copy.activeHistoryID = activeHistoryID
        copy.cachedPreviewPaper = cachedPreviewPaper
        return copy
    }

    func check(_ rect: CGRect) {
        activeHistoryID = nil
        selection = nil
        sourceKey = nil
        thumbnail = nil
        run { model in
            let window = WindowInfo.under(rect)
            async let found = model.finder.paper(in: window)
            let shots = try await Capture.images(of: rect, window: window)
            model.thumbnail = shots.selection
            model.phase = .working("Reading the paper…")
            let paper = await found
            model.sourceKey = paper.sourceKey
            let selection = Selection(image: shots.selection, window: shots.window, paper: paper.paper,
                                      paperNote: paper.note, contextStatus: paper.status)
            model.selection = selection
            let report = try await model.ask(selection)
            try Task.checkCancellation()
            model.report = report
            model.recordGlossary(for: report)
            model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: selection)
        }
    }

    /// Checks an equation image or LaTeX/text currently on the clipboard, still attempting silent paper lookup on the frontmost window.
    func checkClipboard() {
        let pasteboard = NSPasteboard.general
        let clipImage = NSImage(pasteboard: pasteboard)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let clipText = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clipImage != nil || (clipText?.isEmpty == false) else {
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
        thumbnail = clipImage
        cachedPreviewPaper = nil
        run { model in
            let frontWindow = WindowInfo.all.first { $0.pid != getpid() }
            let found = await model.finder.paper(in: frontWindow)
            model.sourceKey = found.sourceKey
            let status: ContextStatus = found.paper != nil
                ? found.status
                : .selectionOnly(reason: "Read from clipboard without a paper — attach or drop a PDF for paper context.")
            let sel: Selection
            if let clipImage {
                sel = Selection(image: clipImage, window: nil, paper: found.paper, paperNote: found.paper != nil ? found.note : nil, contextStatus: status)
            } else {
                sel = Selection(clipboardText: clipText ?? "", paper: found.paper, paperNote: found.paper != nil ? found.note : nil, contextStatus: status)
            }
            model.selection = sel
            let report = try await model.ask(sel)
            try Task.checkCancellation()
            model.report = report
            model.recordGlossary(for: report)
            model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: sel)
        }
    }

    /// Asks the model anew about the same selection.
    func again() {
        guard let selection else { return }
        run { model in
            let report = try await model.ask(selection)
            try Task.checkCancellation()
            model.report = report
            model.recordGlossary(for: report)
            if let id = model.activeHistoryID {
                model.history?.update(id, report: report)
            } else {
                model.activeHistoryID = model.history?.record(report, thumbnail: model.thumbnail, selection: selection)
            }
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
                if let id = activeHistoryID { history?.update(id, report: fresh) }
                isEdited = false
                phase = .done
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }

    /// Updates the current check with a natural-language or LaTeX instruction.
    func refine(_ instruction: String) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let current = report else { return }
        task?.cancel()
        refineProblem = ""
        phase = .working("Updating with \(ModelProvider.current.label)…")
        task = Task {
            do {
                let fresh = try await Engine(glossary: glossary?.store).refine(current, instruction: trimmed, selection: selection) { stage in
                    Task { @MainActor in if self.isWorking { self.phase = .working(stage.title) } }
                }
                try Task.checkCancellation()
                self.report = fresh
                recordGlossary(for: fresh)
                if let id = activeHistoryID { history?.update(id, report: fresh) }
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

    /// Attaches a user-supplied PDF when silent background scraping couldn't fetch it, caches it for this window, and re-runs the check.
    func attachPDF(_ url: URL) {
        guard let currentSelection = selection else { return }
        guard let paper = Paper(file: url) else {
            refineProblem = "That file couldn't be opened as a PDF."
            return
        }
        task?.cancel()
        refineProblem = ""
        phase = .working("Reading the attached PDF…")
        task = Task {
            await finder.attach(paper, for: sourceKey, fileURL: url)
            var updatedSelection = currentSelection
            updatedSelection.paper = paper
            updatedSelection.paperNote = nil
            updatedSelection.contextStatus = .attachedPDF
            selection = updatedSelection
            do {
                let fresh = try await ask(updatedSelection)
                try Task.checkCancellation()
                report = fresh
                recordGlossary(for: fresh)
                if let id = activeHistoryID {
                    history?.update(id, report: fresh)
                } else {
                    activeHistoryID = history?.record(fresh, thumbnail: thumbnail, selection: updatedSelection)
                }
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

    func show(entryID: UUID, report: Report, thumbnail: CGImage?, selection: Selection?) {
        task?.cancel()
        activeHistoryID = entryID
        self.report = report
        self.thumbnail = thumbnail
        self.selection = selection
        self.sourceKey = nil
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

    private func ask(_ selection: Selection) async throws -> Report {
        try await Engine(glossary: glossary?.store).check(selection) { stage in
            Task { @MainActor in if self.isWorking { self.phase = .working(stage.title) } }
        }
    }

    private func run(_ work: @escaping @MainActor (CheckModel) async throws -> Void) {
        task?.cancel()
        (report, isEdited, refineProblem) = (nil, false, "")
        phase = .working("Capturing…")
        task = Task {
            do {
                try await work(self)
                if !Task.isCancelled { phase = .done }
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }
}
