import AppKit
import QuodCore
import SwiftUI

extension Verdict {
    var symbol: String {
        switch self {
        case .verified: "checkmark.seal.fill"
        case .byDefinition: "equal.circle.fill"
        case .definition: "character.book.closed.fill"
        case .numeric: "number.circle.fill"
        case .approximate: "plusminus.circle.fill"
        case .conditional: "exclamationmark.triangle.fill"
        case .needsContext: "questionmark.circle.fill"
        case .unchecked: "minus.circle.fill"
        case .wrong: "xmark.octagon.fill"
        }
    }
    var color: Color {
        switch self {
        case .verified: Theme.green
        case .byDefinition, .numeric, .approximate: Theme.teal
        case .conditional, .needsContext: Theme.amber
        case .unchecked, .definition: .secondary
        case .wrong: Theme.red
        }
    }
}

struct ResultView: View {
    @ObservedObject var model: CheckModel
    var onOpenSettings: () -> Void = {}
    var onPin: (() -> Void)? = nil
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            banner
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if case .idle = model.phase {
                        Text("Press \(Shortcut.current.title) and drag over the maths to check.").foregroundStyle(.secondary)
                    }
                    if case .failed(let reason) = model.phase {
                        Text(reason).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let status = model.report?.contextStatus, status.isDegradedOrMissing || status == .attachedPDF {
                        ContextBanner(
                            status: status,
                            canAttachPDF: model.canAttachPDF,
                            isWorking: model.isWorking,
                            onAttachPDF: { model.attachPDF($0) },
                            onOpenSettings: onOpenSettings,
                            paperName: model.report?.paperTitle,
                            onRemovePDF: model.canDetachPDF ? { model.detachPDF() } : nil
                        )
                    }
                    if !model.refineProblem.isEmpty {
                        Label(model.refineProblem, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(Theme.amber)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let image = model.thumbnail {
                        Image(decorative: image, scale: 2).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 84)
                            .clipShape(.rect(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                            .accessibilityLabel("The selection")
                    }
                    if let report = model.report { ReportView(model: model, report: report) }
                }
                .padding(14)
            }
            if model.report != nil {
                RefineBar(
                    placeholder: "Refine check (e.g. assume T > 0, check to O(x⁴))…",
                    isDisabled: model.isWorking,
                    suggestions: checkSuggestions(for: model.report),
                    onSubmit: { model.refine($0) }
                )
            }
        }
        .frame(minWidth: 380, idealWidth: 500, maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard model.canAttachPDF else { return false }
            return pdfURL(from: providers) { url in
                if let url { model.attachPDF(url) }
            }
        }
    }

    @ViewBuilder private var banner: some View {
        switch model.phase {
        case .idle:
            Divider()
        case .working(let stage):
            StatusBanner(tint: .secondary, title: stage) {
                ProgressView().controlSize(.small)
            } trailing: {
                Button("Cancel") { model.cancel() }
            }
        case .failed:
            StatusBanner(tint: Theme.red, title: "Could Not Check", titleColor: Theme.red) {
                BannerSymbol(name: "exclamationmark.circle", color: Theme.red)
            } trailing: {
                Button("Try Again") { model.again() }
            }
        case .done:
            if let report = model.report {
                let color = model.isEdited ? Color.secondary : report.overall.color
                StatusBanner(tint: color, title: model.isEdited ? "Changed, Not Checked Yet" : report.overall.title,
                             subtitle: summary(report), titleColor: model.isEdited || color == .secondary ? .primary : color) {
                    BannerSymbol(name: model.isEdited ? "pencil.circle" : report.overall.symbol, color: color)
                } trailing: {
                    if model.isEdited {
                        Button("Check Again") { model.recheck() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                            .help("Check your changes with the math engine; nothing is sent to a model")
                    }
                }
            }
        }
    }

    /// Where the selection came from, after how many of several steps fail.
    private func summary(_ report: Report) -> String {
        let source = report.paperTitle.map { title in report.page.map { "\(title), page \($0)" } ?? title } ?? "Without the paper"
        let wrong = report.results.filter { $0.verdict == .wrong }.count
        guard !model.isEdited, report.results.count > 1, wrong > 0 else { return source }
        return "\(wrong) of \(report.results.count) steps \(wrong == 1 ? "fails" : "fail") · \(source)"
    }

    private func checkSuggestions(for report: Report?) -> [RefineSuggestion] {
        guard let report else { return [] }
        var chips: [RefineSuggestion] = [
            RefineSuggestion(label: "Natural units (ħ=c=1)", prompt: "Assume natural units ħ = c = 1"),
            RefineSuggestion(label: "Assume real & positive", prompt: "Assume all free parameters are real and positive"),
            RefineSuggestion(label: "Check as Taylor expansion", prompt: "Check this as a leading-order Taylor expansion"),
        ]
        if report.results.isEmpty && !report.plan.defines.isEmpty {
            chips.insert(RefineSuggestion(label: "Check against governing law", prompt: "Check this formula against the governing equation or law in the paper"), at: 0)
        }
        return chips
    }
}

/// The buttons in the check window's title bar.
struct CheckToolbar: View {
    @ObservedObject var model: CheckModel
    var onPin: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 2) {
            if let report = model.report {
                Menu {
                    Button("Copy Markdown") { ExportHelpers.copyText(report.markdownSummary()) }
                        .disabled(!model.canExport)
                    Button("Copy LaTeX") { ExportHelpers.copyText(report.plan.latex.joined(separator: "\n")) }
                } label: {
                    TitleBarIcon(name: "doc.on.doc")
                }
                .menuIndicator(.hidden)
                .help("Copy a Markdown summary, or the LaTeX")
                .accessibilityLabel("Copy")
                Button { model.again() } label: { TitleBarIcon(name: "arrow.clockwise") }
                    .disabled(!model.canReadAgain || model.isWorking)
                    .help(model.canReadAgain ? "Read Again: ask the model to read the selection again" : "The original selection is not kept from earlier sessions")
                    .accessibilityLabel("Read Again")
                if let onPin {
                    Button(action: onPin) { TitleBarIcon(name: "pin") }
                        .help("Pin: keep this result open in its own window")
                        .accessibilityLabel("Pin")
                }
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .padding(.trailing, 8)
    }
}

private struct ReportView: View {
    @ObservedObject var model: CheckModel
    let report: Report
    @AppStorage("showsScript") private var showsScript = false

    /// What fails comes first; the rest keep the order they have in the derivation.
    private var results: [StepResult] {
        report.results.filter { $0.verdict == .wrong } + report.results.filter { $0.verdict != .wrong }
    }

    var body: some View {
        ForEach(report.limits, id: \.self) { limit in
            Label(limit, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
        }
        TitledSection("Read As") {
            Card {
                VStack(spacing: 10) {
                    ForEach(report.plan.latex, id: \.self) { FormulaView(tex: $0, size: 17) }
                }
                .frame(maxWidth: .infinity)
                .padding(12)
            }
        }
        if report.results.isEmpty {
            MathText(report.plan.defines + " It makes no claim, so there is nothing to check.").textSelection(.enabled)
        } else {
            TitledSection("Checked") {
                Card {
                    ForEach(results) { result in
                        if result.id != results.first?.id { Divider() }
                        StepView(model: model, result: result)
                    }
                }
            }
        }
        let given = report.plan.context.filter { !$0.isClaim }
        if !report.plan.context.isEmpty || !report.plan.missing.isEmpty {
            TitledSection("Taken as Given") {
                Card {
                    ForEach(given) { item in
                        if item.id != given.first?.id { Divider() }
                        ContextRow(model: model, item: item).padding(.horizontal, 12).padding(.vertical, 9)
                    }
                    ForEach(report.plan.missing, id: \.self) { item in
                        if !given.isEmpty || item != report.plan.missing.first { Divider() }
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "questionmark.circle").foregroundStyle(Theme.amber).accessibilityLabel("Missing")
                            MathText("$\(item.latex)$ is not defined. \(item.why)")
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                    }
                }
            }
        }
        if !report.results.isEmpty, !report.script.isEmpty {
            let active = report.backend ?? .wolfram
            FoldingCard(title: active.scriptTitle, isOpen: $showsScript) {
                HStack(spacing: 6) {
                    Button(active.openActionTitle) { ExportHelpers.openScript(script: report.script, prefix: "quod-check", fileExtension: active.fileExtension) }
                        .help(active == .sympy ? "Write a temporary .py file and open it" : "Write a temporary .wl file and open it in Mathematica / Wolfram")
                    Button("Copy Script") { ExportHelpers.copyText(report.script) }
                        .help(active == .sympy ? "Copy the standalone Python/SymPy script" : "Copy the whole script, which runs the same check in Mathematica")
                }
                .controlSize(.small)
                if active == .sympy {
                    Text("A shorter script to try the check yourself. It does not repeat all of Quod's tests. A step for which it would show something else is only listed.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text(active == .sympy ? report.script : Checker.shownCall(report.script)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        Text("Read by \(ModelProvider.label(report.plan.model, report.effort))\(report.kernel.isEmpty ? "" : "; checked by \(report.kernel)"); \(Int(report.seconds.rounded())) seconds").font(.caption).foregroundStyle(.secondary)
    }
}

private struct StepView: View {
    @ObservedObject var model: CheckModel
    let result: StepResult
    @State private var isOpen = false
    @State private var showsWorking = false

    var body: some View {
        let step = result.step
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: result.verdict.symbol).foregroundStyle(result.verdict.color).accessibilityHidden(true)
                Text(result.verdict.title).fontWeight(.semibold).accessibilityLabel("Step \(step.id): \(result.verdict.title)").accessibilityAddTraits(.isHeader)
            }
            // With equations, what was done is the statement below; the model's words for it are left out.
            if !step.operation.isEmpty, step.equations.isEmpty {
                MathText(step.operation, size: 11).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            // As Wolfram read the two sides, so a misreading shows.
            // With an equation and nothing on the left, the claim is the equation itself, which is listed below.
            if !result.readLeft.isEmpty, step.equations.isEmpty || !step.left.isEmpty {
                FormulaView(tex: result.readRight.isEmpty ? result.readLeft : result.readLeft + " = " + result.readRight, size: 15)
                    .help("The expression Wolfram checked, set back as maths by Wolfram")
            }
            // A function that goes into the equations is what is tested, so it is shown here and not among what is given.
            if step.left.isEmpty, !step.equations.isEmpty, let claim = model.report?.plan.context.first(where: \.isClaim) {
                FormulaView(tex: model.report?.shown[claim.code] ?? claim.latex, size: 15)
            }
            MathText(result.finding).textSelection(.enabled)
            // What Wolfram made of what is listed below, for whoever wants to follow it.
            if !result.worked.isEmpty {
                let backend = model.report?.backend ?? .wolfram
                DisclosureGroup(backend.workingTitle, isExpanded: $showsWorking) {
                    VStack(alignment: .leading, spacing: 6) {
                        working(step.left.isEmpty ? "The equations with the formula put in" : "The equations with the definitions put in", result.worked)
                        if !result.solved.isEmpty { working("Solved for it", "\(result.readLeft) = \(result.solved)") }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
                .font(.callout)
            }
            if !step.note.isEmpty, step.note != result.finding { MathText(step.note, size: 11).foregroundStyle(.secondary) }
            DisclosureGroup("Exact Expressions", isExpanded: $isOpen) {
                let backend = model.report?.backend ?? .wolfram
                VStack(alignment: .leading, spacing: 6) {
                    if !step.equations.isEmpty, step.left.isEmpty {
                        Text("Edit the equations under Taken as Given.").font(.caption).foregroundStyle(.secondary)
                    } else if step.claim != nil {
                        code("Statement", text: step.claim ?? "") { value, step in step.claim = value }
                    } else {
                        code("Left side", text: step.left) { value, step in step.left = value }
                        code("Right side", text: step.right) { value, step in step.right = value }
                    }
                    if !result.statement.isEmpty {
                        used(result.asWritten ? "Statement given to \(backend.displayName): what is listed, and what it should imply"
                             : "Statement given to \(backend.displayName), with the definitions already put in",
                             backend == .sympy ? result.statement : Checker.laidOut(result.statement))
                        used("Its answer", result.decided == "Undecided" ? "Returned neither True nor False" : result.decided)
                    } else if result.evidence == nil, let evaluated = result.evaluated, !evaluated.isEmpty {
                        used("Evaluated in \(backend.displayName), after Quod put the definitions in", backend == .sympy ? evaluated : Checker.laidOut(evaluated))
                        if let out = result.evaluatedResult, !out.isEmpty {
                            used("\(backend.displayName) returned", out)
                        }
                    }
                    ForEach(Array((result.evidence ?? []).enumerated()), id: \.offset) { _, item in
                        used(item.label, Checker.laidOut(item.code))
                        used("\(backend.displayName) returned", item.returned)
                    }
                    // Where the statement as written or the calls above settled it, the sides Quod worked out add nothing.
                    let settled = result.asWritten && result.decided == "True" || result.evidence != nil
                    if !settled, !result.usedLeft.isEmpty { used(step.equations.isEmpty || step.left.isEmpty ? "Left side with the definitions put in" : "Solved from the equation", result.usedLeft) }
                    if !settled, !result.usedRight.isEmpty { used("Right side with the definitions put in", result.usedRight) }
                }
                .padding(.top, 4)
            }
            .font(.callout)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func working(_ label: String, _ tex: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MathText(label, size: 11).foregroundStyle(.secondary)
            FormulaView(tex: tex, size: 14)
        }
    }

    private func code(_ label: String, text: String, set: @escaping (String, inout PlannedStep) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: Binding(get: { text }, set: { value in
                guard value != text else { return }
                model.edit { plan in if let index = plan.steps.firstIndex(where: { $0.id == result.id }) { set(value, &plan.steps[index]) } }
            }), axis: .vertical).labelsHidden().font(.system(size: 11, design: .monospaced)).textFieldStyle(.roundedBorder)
        }
    }

    private func used(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ContextRow: View {
    @ObservedObject var model: CheckModel
    let item: ContextItem
    @State private var isOpen = false

    var body: some View {
        // As Wolfram set the code that ran; the model's own writing of it only where nothing ran.
        let formula = FormulaView(tex: model.report?.shown[item.code] ?? item.latex, size: 14).fixedSize(horizontal: false, vertical: true)
        let marks = HStack(spacing: 6) {
            GroundingBadge(grounding: item.grounding, quote: item.quote, paper: model.previewPaper)
            if !item.grounding.isGrounded {
                Button("Confirm") { model.confirmContext(item.id) }
                    .controlSize(.mini)
                    .accessibilityLabel(Speech.name("Confirm", item.latex))
                    .help("Mark this assumption as confirmed by you and remember it for this paper")
            }
            Button { isOpen.toggle() } label: { Image(systemName: "pencil") }.buttonStyle(.borderless).accessibilityLabel(Speech.name("Edit", item.latex)).accessibilityValue(isOpen ? "Expanded" : "Collapsed").help("Edit what Wolfram is given")
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("Use this", isOn: Binding(get: { item.isEnabled }, set: { on in change { $0.isEnabled = on } })).labelsHidden().toggleStyle(.checkbox)
                .accessibilityLabel(Speech.name("Use", item.latex))
            VStack(alignment: .leading, spacing: 4) {
                // A long one gets the whole width, with its marks above it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { formula; Spacer(minLength: 0); marks }
                    VStack(alignment: .leading, spacing: 4) { HStack { Spacer(minLength: 0); marks }; formula }
                }
                if !item.quote.isEmpty, item.grounding.isGrounded, item.grounding != .user {
                    Text("“\(item.quote.replacingOccurrences(of: "\n", with: " "))”").font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
                if isOpen {
                    TextField("Wolfram", text: Binding(get: { item.wolfram }, set: { value in
                        if value != item.wolfram { change { $0.wolfram = value; $0.latex = Self.typed(value, for: $0); $0.grounding = .user } }
                    }), axis: .vertical).font(.system(size: 11, design: .monospaced)).textFieldStyle(.roundedBorder)
                }
            }
        }
        .opacity(item.isEnabled ? 1 : 0.5)
    }

    /// The maths no longer fits once the code was edited, so the code stands in for it.
    private static func typed(_ code: String, for item: ContextItem) -> String {
        let plain = code.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "{", with: "\\{").replacingOccurrences(of: "}", with: "\\}")
        return item.kind == .definition ? "\\text{\(item.symbol.replacingOccurrences(of: "\\", with: "")) = \(plain)}" : "\\text{\(plain)}"
    }

    private func change(_ edit: @escaping (inout ContextItem) -> Void) {
        model.edit { plan in if let index = plan.context.firstIndex(where: { $0.id == item.id }) { edit(&plan.context[index]) } }
    }

}

struct GroundingBadge: View {
    let grounding: Grounding
    /// What stands where the paper doesn't say it.
    var unfound = (text: "Not in Paper", help: "The model added this. A result that needs it counts only as conditional, unless it is routine, such as a quantity being real. The result then says so")
    var quote: String = ""
    var paper: Paper? = nil

    @State private var showingPreview = false

    private var previewPage: Int? {
        if case .paper(let page) = grounding, paper?.hasPictures == true {
            return page
        }
        return nil
    }

    var body: some View {
        let (text, color, help): (String, Color, String) = switch grounding {
        case .paper(let page): ("Page \(page)", Theme.green, previewPage != nil ? "Quod found these words on page \(page) — click to preview" : "Quod found these words on page \(page)")
        case .screen: ("On Screen", Theme.teal, "Read on screen, in your selection or with no paper to look it up in")
        case .user: ("You", Theme.blue, "You wrote or confirmed this")
        case .notFound: (unfound.text, Theme.amber, unfound.help)
        }
        let pill = Text(text).font(.caption.weight(.medium)).foregroundStyle(color).padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.14), in: .capsule).fixedSize().help(help)
        if let page = previewPage, let paper {
            Button {
                showingPreview.toggle()
            } label: {
                pill
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Found on page \(page)")
            .accessibilityHint("Shows the page")
            .popover(isPresented: $showingPreview, arrowEdge: .bottom) {
                PagePreviewPopover(paper: paper, page: page, quote: quote)
            }
        } else {
            pill
        }
    }
}
