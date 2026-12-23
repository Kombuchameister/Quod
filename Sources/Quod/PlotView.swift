import AppKit
import QuodCore
import SwiftUI

extension PlotKind {
    var symbol: String {
        switch self {
        case .line: "chart.xyaxis.line"
        case .parametric: "scribble.variable"
        case .surface: "cube"
        case .contour: "target"
        case .density: "square.grid.3x3.fill"
        case .vector: "wind"
        case .implicit: "circle.dashed"
        }
    }
}

struct PlotView: View {
    @ObservedObject var model: PlotModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    // Once the picture is there it takes the selection's place at the top.
                    if model.report == nil, let image = model.thumbnail { thumbnail(image) }
                    if let report = model.report { PlotReportView(model: model, report: report) }
                    if model.report != nil, let image = model.thumbnail { DisclosureGroup("The Selection") { thumbnail(image) }.font(.callout) }
                }
                .padding(16)
            }
            if model.report != nil { footer }
        }
        .frame(minWidth: 420, idealWidth: 520, maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
    }

    private func thumbnail(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 2).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 84)
            .clipShape(.rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            .accessibilityLabel("The selection")
    }

    @ViewBuilder private var header: some View {
        switch model.phase {
        case .idle:
            Text("Press \(Shortcut.current(.plot).title) and drag over the maths to plot.").foregroundStyle(.secondary)
        case .working(let stage):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(stage).font(.headline)
                Spacer()
                Button("Cancel") { model.cancel() }
            }
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 6) {
                Label("Couldn't Plot", systemImage: "exclamationmark.circle.fill").font(.headline)
                Text(reason).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { model.again() }
            }
        case .done:
            if let report = model.report {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.isEdited ? "Changed, Not Drawn Yet" : report.plan.kind.title).font(.title2.weight(.semibold))
                    Text(source(report)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func source(_ report: PlotReport) -> String {
        guard let title = report.paperTitle else { return "Selection only, without the paper" }
        return report.page.map { "\(title), page \($0)" } ?? title
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Read Again") { model.again() }.disabled(!model.canReadAgain || model.isWorking)
                .help(model.canReadAgain ? "Ask the model to read the selection again" : "The original selection isn't kept from earlier sessions")
            Button("Redraw") { model.redraw() }.disabled(!model.isEdited || model.isWorking).keyboardShortcut(.defaultAction)
                .help("Draw your changes with Wolfram; nothing is sent to a model")
        }
        .controlSize(.small)
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(.bar)
    }
}

private struct PlotReportView: View {
    @ObservedObject var model: PlotModel
    let report: PlotReport

    var body: some View {
        if !model.redrawProblem.isEmpty { warning(model.redrawProblem) }
        if let picture = NSImage(data: report.image) {
            // Always on white, as Wolfram draws it, like a figure in the paper.
            Image(nsImage: picture).resizable().scaledToFit().padding(6).frame(maxWidth: .infinity)
                .background(.white, in: .rect(cornerRadius: 8))
                .opacity(model.isEdited ? 0.6 : 1)
                .accessibilityLabel("\(report.plan.kind.title). \(report.plan.reason)")
                .contextMenu { Button("Copy Image") { copy(picture) } }
                .onDrag { NSItemProvider(object: picture) }
        }
        ForEach(report.notes + report.limits, id: \.self) { warning($0) }
        section("Plotted") {
            Button("Copy Image") { if let picture = NSImage(data: report.image) { copy(picture) } }
        } content: {
            ForEach(report.tex, id: \.self) { FormulaView(tex: $0, size: 15) }
            DisclosureGroup("Exact Expressions") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.plan.curves) { curve in
                        field("Expression \(curve.id)", curve.wolfram) { value, plan in
                            if let at = plan.curves.firstIndex(where: { $0.id == curve.id }) { plan.curves[at].wolfram = value }
                        }
                    }
                    Text("With the values put in, Wolfram drew:").font(.caption).foregroundStyle(.secondary)
                    ForEach(report.plotted, id: \.self) { code($0) }
                }
                .padding(.top, 4)
            }
            .font(.callout)
        }
        section("Over") { EmptyView() } content: {
            ForEach(report.plan.variables) { variable in
                HStack(spacing: 8) {
                    FormulaView(tex: variable.latex, size: 14).frame(width: 56, alignment: .leading)
                    Text("from").foregroundStyle(.secondary)
                    field("From", variable.from) { value, plan in
                        if let at = plan.variables.firstIndex(where: { $0.id == variable.id }) { plan.variables[at].from = value }
                    }
                    Text("to").foregroundStyle(.secondary)
                    field("To", variable.to) { value, plan in
                        if let at = plan.variables.firstIndex(where: { $0.id == variable.id }) { plan.variables[at].to = value }
                    }
                }
            }
        }
        if !report.plan.parameters.isEmpty {
            section("Values") { EmptyView() } content: {
                ForEach(report.plan.parameters) { parameter in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            FormulaView(tex: parameter.latex, size: 14).frame(width: 56, alignment: .leading)
                            Text("=").foregroundStyle(.secondary)
                            field("Value", parameter.value) { value, plan in
                                if let at = plan.parameters.firstIndex(where: { $0.id == parameter.id }) {
                                    (plan.parameters[at].value, plan.parameters[at].grounding) = (value, .user)
                                }
                            }
                            .frame(maxWidth: 110)
                            Spacer(minLength: 0)
                            GroundingBadge(grounding: parameter.grounding, unfound: ("Chosen", "The paper doesn't give this number; it only illustrates"))
                        }
                        if parameter.grounding != .user, !parameter.why.isEmpty { MathText(parameter.why, size: 11).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        if !report.plan.context.isEmpty {
            section("Taken as Given") { EmptyView() } content: {
                ForEach(report.plan.context) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        FormulaView(tex: item.latex, size: 14).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        GroundingBadge(grounding: item.grounding, unfound: ("Not in Paper", "The model added this"))
                    }
                }
            }
        }
        if !report.plan.reason.isEmpty { MathText(report.plan.reason, size: 11).foregroundStyle(.secondary) }
        section("Wolfram Script") {
            Button("Copy Script") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(report.script, forType: .string) }
                .help("Copy the whole script, which draws the same picture in Mathematica")
        } content: {
            code(Plotter.call(report.plan)).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
        }
        Text("Read by \(ModelProvider.label(report.plan.model, report.effort)); drawn by \(report.kernel); \(Int(report.seconds.rounded())) seconds").font(.caption).foregroundStyle(.secondary)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    private func code(_ text: String) -> some View {
        Text(text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ label: String, _ text: String, set: @escaping (String, inout PlotPlan) -> Void) -> some View {
        TextField(label, text: Binding(get: { text }, set: { value in
            if value != text { model.edit { set(value, &$0) } }
        }), axis: .vertical).labelsHidden().font(.system(size: 11, design: .monospaced)).textFieldStyle(.roundedBorder)
            .onSubmit { model.redraw() }.accessibilityLabel(label)
    }

    private func section<Accessory: View, Content: View>(_ title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title).font(.headline).accessibilityAddTraits(.isHeader); Spacer(); accessory().controlSize(.small) }
            content()
        }
    }

    private func copy(_ picture: NSImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([picture])
    }
}
