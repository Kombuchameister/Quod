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
        case .verified: .green
        case .byDefinition, .numeric, .approximate: .teal
        case .conditional, .needsContext: .orange
        case .unchecked, .definition: .secondary
        case .wrong: .red
        }
    }
}

struct ResultView: View {
    @ObservedObject var model: CheckModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if let image = model.thumbnail {
                        Image(decorative: image, scale: 2).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 84)
                            .clipShape(.rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                            .accessibilityLabel("The selection")
                    }
                    if let report = model.report { ReportView(model: model, report: report) }
                }
                .padding(16)
            }
            if model.report != nil { footer }
        }
        .frame(minWidth: 380, idealWidth: 460, maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
    }

    @ViewBuilder private var header: some View {
        switch model.phase {
        case .idle:
            Text("Press \(Shortcut.current.title) and drag over the maths to check.").foregroundStyle(.secondary)
        case .working(let stage):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(stage).font(.headline)
                Spacer()
                Button("Cancel") { model.cancel() }
            }
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 6) {
                Label("Couldn't Check", systemImage: "exclamationmark.circle.fill").font(.headline)
                Text(reason).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { model.again() }
            }
        case .done:
            if let report = model.report {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: report.overall.symbol).foregroundStyle(report.overall.color).font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.isEdited ? "Changed, Not Checked Yet" : report.overall.title).font(.title2.weight(.semibold))
                        Text(source(report)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .opacity(model.isEdited ? 0.6 : 1)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func source(_ report: Report) -> String {
        guard let title = report.paperTitle else { return "Selection only, without the paper" }
        return report.page.map { "\(title), page \($0)" } ?? title
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Read Again") { model.again() }.disabled(!model.canReadAgain || model.isWorking)
                .help(model.canReadAgain ? "Ask the model to read the selection again" : "The original selection isn't kept from earlier sessions")
            Button("Check Again") { model.recheck() }.disabled(!model.isEdited || model.isWorking).keyboardShortcut(.defaultAction)
                .help("Check your changes with Wolfram; nothing is sent to a model")
        }
        .controlSize(.small)
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(.bar)
    }
}

private struct ReportView: View {
    @ObservedObject var model: CheckModel
    let report: Report

    var body: some View {
        ForEach(report.limits, id: \.self) { limit in
            Label(limit, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        section("Read As") {
            Button("Copy LaTeX") { copy(report.plan.latex.joined(separator: "\n")) }
        } content: {
            ForEach(report.plan.latex, id: \.self) { FormulaView(tex: $0) }
        }
        if report.results.isEmpty {
            MathText(report.plan.defines + " It makes no claim, so there is nothing to check.").textSelection(.enabled)
        } else {
            section("Checked") { EmptyView() } content: {
                ForEach(report.results) { StepView(model: model, result: $0) }
            }
        }
        if !report.plan.context.isEmpty || !report.plan.missing.isEmpty {
            section("Taken as Given") { EmptyView() } content: {
                ForEach(report.plan.context.filter { !$0.isClaim }) { ContextRow(model: model, item: $0) }
                ForEach(report.plan.missing, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "questionmark.circle").foregroundStyle(.orange).accessibilityLabel("Missing")
                        MathText("$\(item.latex)$ isn't defined. \(item.why)")
                    }
                }
            }
        }
        if !report.results.isEmpty { section("Wolfram Script") {
            Button("Copy Script") { copy(report.script) }.help("Copy the whole script, which gives the same answer in Mathematica")
        } content: {
            Text(Checker.call(steps: report.plan.steps, context: report.plan.context)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
        } }
        Text("Read by \(ModelProvider.label(report.plan.model, report.effort))\(report.kernel.isEmpty ? "" : "; checked by \(report.kernel)"); \(Int(report.seconds.rounded())) seconds").font(.caption).foregroundStyle(.secondary)
    }

    private func section<Accessory: View, Content: View>(_ title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title).font(.headline).accessibilityAddTraits(.isHeader); Spacer(); accessory().controlSize(.small) }
            content()
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
                Image(systemName: result.verdict.symbol).foregroundStyle(result.verdict.color)
                Text(result.verdict.title).fontWeight(.medium)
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
                DisclosureGroup("Wolfram's Working", isExpanded: $showsWorking) {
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
                        used(result.asWritten ? "Statement given to Wolfram: what is listed, and what it should imply"
                             : "Statement given to Wolfram, with the definitions already put in", Checker.laidOut(result.statement))
                        used("Its answer", result.decided == "Undecided" ? "Returned neither True nor False" : result.decided)
                    }
                    if !result.usedLeft.isEmpty { used(step.equations.isEmpty || step.left.isEmpty ? "Left side with the definitions put in" : "Solved from the equation", result.usedLeft) }
                    if !result.usedRight.isEmpty { used("Right side with the definitions put in", result.usedRight) }
                }
                .padding(.top, 4)
            }
            .font(.callout)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 8))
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
        let marks = HStack(spacing: 8) {
            GroundingBadge(grounding: item.grounding)
            Button { isOpen.toggle() } label: { Image(systemName: "pencil") }.buttonStyle(.borderless).accessibilityLabel("Edit").help("Edit what Wolfram is given")
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("Use this", isOn: Binding(get: { item.isEnabled }, set: { on in change { $0.isEnabled = on } })).labelsHidden().toggleStyle(.checkbox)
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
                    if !item.grounding.isGrounded { Button("I Confirm This") { change { $0.grounding = .user } }.controlSize(.small) }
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
    var unfound = (text: "Not in Paper", help: "The model added this. A result that needs it counts only as conditional")

    var body: some View {
        let (text, color, help): (String, Color, String) = switch grounding {
        case .paper(let page): ("Page \(page)", .green, "Quod found these words on page \(page)")
        case .screen: ("On Screen", .teal, "Read on screen; there was no paper to look it up in")
        case .user: ("You", .blue, "You wrote or confirmed this")
        case .notFound: (unfound.text, .orange, unfound.help)
        }
        return Text(text).font(.caption.weight(.medium)).foregroundStyle(color).padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.14), in: .capsule).fixedSize().help(help)
    }
}
