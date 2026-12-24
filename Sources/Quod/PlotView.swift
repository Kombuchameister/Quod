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
    var onOpenSettings: () -> Void = {}
    var onPin: (() -> Void)? = nil
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            banner
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if case .idle = model.phase {
                        Text("Press \(Shortcut.current(.plot).title) and drag over the maths to plot.").foregroundStyle(.secondary)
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
                            onRemovePDF: model.canDetachPDF ? { model.detachPDF() } : nil,
                            removeTitle: "Remove and Plot Again"
                        )
                    }
                    // Once the picture is there it takes the selection's place at the top.
                    if model.report == nil, let image = model.thumbnail { thumbnail(image) }
                    if let report = model.report { PlotReportView(model: model, report: report) }
                    if model.report != nil, let image = model.thumbnail { DisclosureGroup("The Selection") { thumbnail(image) }.font(.callout) }
                }
                .padding(14)
            }
            if model.report != nil {
                RefineBar(
                    placeholder: "Refine plot (e.g. slice at ky = 0, switch to contour, overlay J = 0.5, 1)…",
                    isDisabled: model.isWorking,
                    suggestions: plotSuggestions(for: model.report),
                    onSubmit: { model.refine($0) }
                )
            }
        }
        .frame(minWidth: 420, idealWidth: 540, maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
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

    private func thumbnail(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 2).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 84)
            .clipShape(.rect(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            .accessibilityLabel("The selection")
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
            StatusBanner(tint: Theme.red, title: "Could Not Plot", titleColor: Theme.red) {
                BannerSymbol(name: "exclamationmark.circle", color: Theme.red)
            } trailing: {
                Button("Try Again") { model.again() }
            }
        case .done:
            if let report = model.report {
                StatusBanner(tint: model.isEdited ? .secondary : Theme.blue,
                             title: model.isEdited ? "Changed, Not Drawn Yet" : report.plan.kind.title, subtitle: source(report)) {
                    BannerSymbol(name: model.isEdited ? "pencil.circle" : report.plan.kind.symbol, color: model.isEdited ? .secondary : Theme.blue)
                } trailing: {
                    if model.isEdited {
                        Button("Redraw") { model.redraw() }.buttonStyle(.borderedProminent).disabled(model.isWorking).keyboardShortcut(.defaultAction)
                            .help("Draw your changes with the math engine; nothing is sent to a model")
                    }
                }
            }
        }
    }

    private func source(_ report: PlotReport) -> String {
        guard let title = report.paperTitle else { return "Without the paper" }
        return report.page.map { "\(title), page \($0)" } ?? title
    }

    private func plotSuggestions(for report: PlotReport?) -> [RefineSuggestion] {
        guard let report else { return [] }
        var chips: [RefineSuggestion] = []
        if let firstParam = report.plan.parameters.first {
            let name = firstParam.latex.isEmpty ? firstParam.name : firstParam.latex
            chips.append(RefineSuggestion(label: "Sweep \(name)", prompt: "Overlay 3 representative values of \(name) on the same plot"))
        }
        if report.notes.contains(where: { $0.localizedCaseInsensitiveContains("complex") }) {
            chips.append(RefineSuggestion(label: "Magnitude & phase", prompt: "Plot the magnitude and phase instead of real and imaginary parts"))
        }
        if report.plan.kind == .surface || report.plan.kind == .contour || report.plan.kind == .density {
            if report.plan.variables.count >= 2 {
                let v = report.plan.variables[1].latex
                chips.append(RefineSuggestion(label: "1D slice in \(v)", prompt: "Make a 1D line plot slice at a representative value of \(v)"))
            }
        }
        chips.append(RefineSuggestion(label: "Asymptotic limit", prompt: "Overlay the asymptotic behavior for large variable values"))
        return Array(chips.prefix(4))
    }
}

/// The buttons in the plot window's title bar.
struct PlotToolbar: View {
    @ObservedObject var model: PlotModel
    var onPin: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 2) {
            if model.report != nil {
                Button { model.again() } label: { TitleBarIcon(name: "arrow.clockwise") }
                    .disabled(!model.canReadAgain || model.isWorking)
                    .help(model.canReadAgain ? "Read Again: ask the model to read the selection again" : "The original selection is not kept from earlier sessions")
                    .accessibilityLabel("Read Again")
                if let onPin {
                    Button(action: onPin) { TitleBarIcon(name: "pin") }
                        .help("Pin: keep this plot open in its own window")
                        .accessibilityLabel("Pin")
                }
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .padding(.trailing, 8)
    }
}

private struct PlotReportView: View {
    @ObservedObject var model: PlotModel
    let report: PlotReport
    @State private var sliderBounds: [Int: ClosedRange<Double>] = [:]
    @State private var logSliders: Set<Int> = []
    @State private var isExportingPDF = false
    @State private var preferStaticImage = false
    @State private var interactiveState = PlotInteractiveState()
    @AppStorage("showsPlotScript") private var showsScript = false

    private static let scalarKinds: [PlotKind] = [.surface, .contour, .density]

    var body: some View {
        if !model.redrawProblem.isEmpty { warning(model.redrawProblem) }
        if Self.scalarKinds.contains(report.plan.kind) {
            Picker("Style", selection: Binding(
                get: { report.plan.kind },
                set: { newKind in
                    guard newKind != report.plan.kind else { return }
                    model.edit { $0.kind = newKind }
                    model.redraw()
                }
            )) {
                Text("3D").tag(PlotKind.surface)
                Text("Contour").tag(PlotKind.contour)
                Text("Density").tag(PlotKind.density)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(model.isWorking)
        }
        let interactiveData = report.seriesData.flatMap { $0.hasDrawablePoints ? $0 : nil }
        let canResetPlotView = interactiveState.isModified || model.canResetRange
        if interactiveData != nil || model.canResetRange {
            HStack(spacing: 8) {
                Spacer()
                if canResetPlotView {
                    Button("Reset View") {
                        interactiveState.resetAll()
                        if model.canResetRange { model.resetRange() }
                    }
                    .controlSize(.small)
                    .disabled(model.isWorking)
                    .help("Restore initial zoom, curves, and range")
                }
                if interactiveData != nil {
                    Picker("View", selection: $preferStaticImage) {
                        Text("Interactive").tag(false)
                        Text("Static").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
        if let interactiveData, !preferStaticImage {
            InteractivePlotView(
                data: interactiveData,
                state: $interactiveState,
                isEdited: model.isEdited,
                canResetRange: model.canResetRange,
                onCopyImage: !model.canExport ? nil : NSImage(data: report.image).map { img in { copy(img) } },
                onApplyRange: interactiveData.isParametric ? nil : { lo, hi in
                    model.edit { plan in
                        guard !plan.variables.isEmpty else { return }
                        plan.variables[0].from = PlotMathValue.format(lo)
                        plan.variables[0].to = PlotMathValue.format(hi)
                    }
                    model.redraw()
                },
                onResetRange: { model.resetRange() }
            )
        } else if let picture = NSImage(data: report.image) {
            // Always on white, as Wolfram draws it, like a figure in the paper.
            Image(nsImage: picture).resizable().scaledToFit().padding(6).frame(maxWidth: .infinity)
                .background(.white, in: .rect(cornerRadius: 8))
                .opacity(model.isEdited ? 0.6 : 1)
                .accessibilityLabel("\(report.plan.kind.title). \(report.plan.reason)")
                .contextMenu { Button("Copy Image") { copy(picture) }.disabled(!model.canExport) }
                .onDrag { model.canExport ? NSItemProvider(object: picture) : NSItemProvider() }
        }
        ForEach(report.notes + report.limits, id: \.self) { warning($0) }
        section("Plotted") {
            HStack(spacing: 6) {
                Button("Copy LaTeX") { ExportHelpers.copyText(report.tex.joined(separator: "\n")) }
                    .disabled(report.tex.isEmpty)
                Menu(isExportingPDF ? "Exporting…" : "Save…") {
                    Button("Save PNG…") { ExportHelpers.saveData(report.image, suggestedName: "quod-plot.png", contentType: .png) }
                    Button("Save Vector PDF…") { exportPDF() }
                }
                .disabled(isExportingPDF || model.isWorking || !model.canExport)
                Button("Copy Image") { if let picture = NSImage(data: report.image) { copy(picture) } }
                    .disabled(!model.canExport)
            }
        } content: {
            Card {
            VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 10) { ForEach(report.tex, id: \.self) { FormulaView(tex: $0, size: 17) } }.frame(maxWidth: .infinity)
            DisclosureGroup("Exact Expressions") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.plan.curves) { curve in
                        field("Expression \(curve.id)", curve.wolfram) { value, plan in
                            if let at = plan.curves.firstIndex(where: { $0.id == curve.id }) { plan.curves[at].wolfram = value }
                        }
                    }
                    Text("With the values put in, \((report.backend ?? .wolfram).displayName) drew:").font(.caption).foregroundStyle(.secondary)
                    ForEach(report.plotted, id: \.self) { code($0) }
                }
                .padding(.top, 4)
            }
            .font(.callout)
            }
            .padding(12)
            }
        }
        section("Over") {
            if report.plan.kind == .line {
                HStack(spacing: 10) {
                    Toggle("Log X", isOn: Binding(
                        get: { report.plan.logX },
                        set: { on in
                            guard on != report.plan.logX else { return }
                            model.edit { $0.logX = on }
                            model.redraw()
                        }
                    ))
                    Toggle("Log Y", isOn: Binding(
                        get: { report.plan.logY },
                        set: { on in
                            guard on != report.plan.logY else { return }
                            model.edit { $0.logY = on }
                            model.redraw()
                        }
                    ))
                }
                .toggleStyle(.checkbox)
                .font(.caption)
                .disabled(model.isWorking)
            }
        } content: {
            VStack(alignment: .leading, spacing: 8) {
            ForEach(report.plan.variables) { variable in
                let canZoom = PlotMathValue.zoomRange(from: variable.from, to: variable.to, factor: 1.0, positiveOnly: false) != nil
                HStack(spacing: 6) {
                    FormulaView(tex: variable.latex, size: 14).frame(width: 56, alignment: .leading)
                    Text("from").foregroundStyle(.secondary)
                    field("From", variable.from) { value, plan in
                        if let at = plan.variables.firstIndex(where: { $0.id == variable.id }) { plan.variables[at].from = value }
                    }
                    Text("to").foregroundStyle(.secondary)
                    field("To", variable.to) { value, plan in
                        if let at = plan.variables.firstIndex(where: { $0.id == variable.id }) { plan.variables[at].to = value }
                    }
                    if canZoom {
                        let isPositive = report.plan.logX && variable.id == report.plan.variables.first?.id
                        Button("−") { zoom(variable: variable, factor: 2.0, positiveOnly: isPositive) }
                            .controlSize(.mini)
                            .accessibilityLabel("Zoom out")
                            .help("Zoom out (×2)")
                            .disabled(model.isWorking)
                        Button("+") { zoom(variable: variable, factor: 0.5, positiveOnly: isPositive) }
                            .controlSize(.mini)
                            .accessibilityLabel("Zoom in")
                            .help("Zoom in (×0.5)")
                            .disabled(model.isWorking)
                    }
                }
            }
            }
            .padding(12)
            .background(Theme.card, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
        }
        if !report.plan.parameters.isEmpty {
            section("Values") {
                if model.canResetValues {
                    Button("Reset") { model.resetValues() }
                        .disabled(model.isWorking)
                        .help("Restore initial parameter values and variable ranges")
                }
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                ForEach(report.plan.parameters) { parameter in
                    let parsed = PlotMathValue.parse(parameter.value)
                    let isLog = logSliders.contains(parameter.id) && (parsed ?? 0) > 0
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            FormulaView(tex: parameter.latex, size: 14).frame(width: 56, alignment: .leading)
                            Text("=").foregroundStyle(.secondary)
                            field(Speech.name("Value of", parameter.latex), parameter.value) { value, plan in
                                if let at = plan.parameters.firstIndex(where: { $0.id == parameter.id }) {
                                    (plan.parameters[at].value, plan.parameters[at].grounding) = (value, .user)
                                }
                                if let numeric = PlotMathValue.parse(value), numeric.isFinite {
                                    expandBounds(for: parameter.id, including: numeric)
                                }
                            }
                            .frame(maxWidth: 110)
                            if let numeric = parsed, numeric > 0 {
                                Toggle("Log", isOn: Binding(
                                    get: { logSliders.contains(parameter.id) },
                                    set: { on in
                                        if on {
                                            logSliders.insert(parameter.id)
                                        } else {
                                            logSliders.remove(parameter.id)
                                        }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .font(.caption2)
                                .controlSize(.mini)
                                .accessibilityLabel(Speech.name("Logarithmic slider for", parameter.latex))
                                .help("Logarithmic slider scale")
                            }
                            Spacer(minLength: 0)
                            GroundingBadge(grounding: parameter.grounding, unfound: ("Chosen", "The paper does not give this number; it only illustrates"), quote: parameter.quote, paper: model.previewPaper)
                        }
                        if let numeric = parsed, numeric.isFinite {
                            if isLog {
                                let lo = max(numeric / 100.0, 1e-9)
                                let hi = max(numeric * 100.0, lo * 10.0)
                                let savedBounds = sliderBounds[parameter.id]
                                let logLo = log10(max((savedBounds?.lowerBound ?? lo) > 0 ? min(savedBounds!.lowerBound, lo) : lo, 1e-9))
                                let logHi = log10(max((savedBounds?.upperBound ?? hi), hi))
                                let clampedLog = min(max(log10(max(numeric, 1e-9)), logLo), logHi)
                                Slider(
                                    value: Binding(
                                        get: { clampedLog },
                                        set: { newLog in
                                            let formatted = PlotMathValue.format(pow(10.0, newLog))
                                            model.edit { plan in
                                                if let at = plan.parameters.firstIndex(where: { $0.id == parameter.id }) {
                                                    plan.parameters[at].value = formatted
                                                    plan.parameters[at].grounding = .user
                                                }
                                            }
                                        }
                                    ),
                                    in: logLo...logHi,
                                    onEditingChanged: { editing in
                                        if !editing { model.redraw() }
                                    }
                                )
                                .controlSize(.small)
                                .disabled(model.isWorking)
                                .accessibilityLabel(Speech.name("Value of", parameter.latex))
                                .accessibilityValue(parameter.value)
                                .padding(.leading, 64)
                            } else {
                                let bounds = sliderBounds[parameter.id] ?? Self.initialBounds(for: numeric)
                                let clamped = min(max(numeric, bounds.lowerBound), bounds.upperBound)
                                Slider(
                                    value: Binding(
                                        get: { clamped },
                                        set: { newValue in
                                            let formatted = PlotMathValue.format(newValue)
                                            model.edit { plan in
                                                if let at = plan.parameters.firstIndex(where: { $0.id == parameter.id }) {
                                                    plan.parameters[at].value = formatted
                                                    plan.parameters[at].grounding = .user
                                                }
                                            }
                                        }
                                    ),
                                    in: bounds,
                                    onEditingChanged: { editing in
                                        if !editing { model.redraw() }
                                    }
                                )
                                .controlSize(.small)
                                .disabled(model.isWorking)
                                .accessibilityLabel(Speech.name("Value of", parameter.latex))
                                .accessibilityValue(parameter.value)
                                .padding(.leading, 64)
                            }
                        }
                        if parameter.grounding != .user, !parameter.why.isEmpty { MathText(parameter.why, size: 11).foregroundStyle(.secondary) }
                    }
                }
                }
                .padding(12)
                .background(Theme.card, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
            }
        }
        if !report.plan.context.isEmpty {
            section("Taken as Given") { EmptyView() } content: {
                Card {
                    ForEach(report.plan.context) { item in
                        if item.id != report.plan.context.first?.id { Divider() }
                        PlotContextRow(model: model, item: item).padding(.horizontal, 12).padding(.vertical, 9)
                    }
                }
            }
        }
        if !report.plan.reason.isEmpty { MathText(report.plan.reason, size: 11).foregroundStyle(.secondary) }
        let active = report.backend ?? .wolfram
        let shownScript = active == .sympy ? report.script : Plotter.call(report.plan)
        FoldingCard(title: active.scriptTitle, isOpen: $showsScript) {
            HStack(spacing: 6) {
                Button(active.openActionTitle) { ExportHelpers.openScript(script: report.script, prefix: "quod-plot", fileExtension: active.fileExtension) }
                    .help(active == .sympy ? "Write a temporary .py file and open it" : "Write a temporary .wl file and open it in Mathematica / Wolfram")
                Button("Copy Script") { ExportHelpers.copyText(report.script) }
                    .help(active == .sympy ? "Copy the standalone Python/SymPy script" : "Copy the whole script, which draws the same picture in Mathematica")
            }
            .controlSize(.small)
            .disabled(!model.canExport)
            code(shownScript).frame(maxWidth: .infinity, alignment: .leading)
        }
        Text("Read by \(ModelProvider.label(report.plan.model, report.effort)); drawn by \(report.kernel); \(Int(report.seconds.rounded())) seconds").font(.caption).foregroundStyle(.secondary)
            .onChange(of: report.seriesData) { _, updated in
                if let updated {
                    interactiveState.sync(with: updated)
                } else {
                    interactiveState.resetAll()
                }
            }
            .onChange(of: report.plan.curves) { _, _ in
                sliderBounds = Self.makeBounds(for: report.plan.parameters)
                interactiveState.resetAll()
            }
            .onAppear {
                if sliderBounds.isEmpty {
                    sliderBounds = Self.makeBounds(for: report.plan.parameters)
                }
            }
    }

    private func zoom(variable: PlotVariable, factor: Double, positiveOnly: Bool) {
        guard let next = PlotMathValue.zoomRange(from: variable.from, to: variable.to, factor: factor, positiveOnly: positiveOnly) else { return }
        model.edit { plan in
            if let at = plan.variables.firstIndex(where: { $0.id == variable.id }) {
                plan.variables[at].from = next.from
                plan.variables[at].to = next.to
            }
        }
        model.redraw()
    }

    private func expandBounds(for id: Int, including value: Double) {
        let current = sliderBounds[id] ?? Self.initialBounds(for: value)
        if value < current.lowerBound {
            sliderBounds[id] = value...current.upperBound
        } else if value > current.upperBound {
            sliderBounds[id] = current.lowerBound...value
        } else {
            sliderBounds[id] = current
        }
    }

    private static func makeBounds(for parameters: [PlotParameter]) -> [Int: ClosedRange<Double>] {
        var result: [Int: ClosedRange<Double>] = [:]
        for parameter in parameters {
            if let value = PlotMathValue.parse(parameter.value), value.isFinite {
                result[parameter.id] = initialBounds(for: value)
            }
        }
        return result
    }

    private static func initialBounds(for value: Double) -> ClosedRange<Double> {
        if value > 0 { return (value * 0.1)...(value * 4.0) }
        if value < 0 { return (value * 3.0)...(-value * 3.0) }
        return -5.0...5.0
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.amber).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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

    private func section<Accessory: View, Content: View>(_ title: String, @ViewBuilder accessory: @escaping () -> Accessory, @ViewBuilder content: @escaping () -> Content) -> some View {
        TitledSection(title: title, accessory: accessory, content: content)
    }

    private func copy(_ picture: NSImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([picture])
    }

    private func exportPDF() {
        isExportingPDF = true
        Task {
            defer { isExportingPDF = false }
            do {
                let targetPref: MathBackendPreference = switch report.backend {
                case .sympy: .sympy
                case .wolfram: .wolfram
                case nil: .current
                }
                let pdf = try await Engine(backend: targetPref, glossary: nil).exportPlotPDF(report)
                ExportHelpers.saveData(pdf, suggestedName: "quod-plot.pdf", contentType: .pdf)
            } catch {
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        }
    }
}

private struct PlotContextRow: View {
    @ObservedObject var model: PlotModel
    let item: ContextItem
    @State private var isOpen = false

    var body: some View {
        let formula = FormulaView(tex: item.latex, size: 14).fixedSize(horizontal: false, vertical: true)
        let marks = HStack(spacing: 6) {
            GroundingBadge(grounding: item.grounding, unfound: ("Not in Paper", "The model added this"), quote: item.quote, paper: model.previewPaper)
            if !item.grounding.isGrounded {
                Button("Confirm") { model.confirmContext(item.id) }
                    .controlSize(.mini)
                    .accessibilityLabel(Speech.name("Confirm", item.latex))
                    .help("Mark this assumption as confirmed by you and remember it for this paper")
            }
            Button { isOpen.toggle() } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .accessibilityLabel(Speech.name("Edit", item.latex))
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .help("Edit what Wolfram is given")
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("Use this", isOn: Binding(get: { item.isEnabled }, set: { on in change { $0.isEnabled = on } }))
                .labelsHidden()
                .accessibilityLabel(Speech.name("Use", item.latex))
                .toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { formula; Spacer(minLength: 0); marks }
                    VStack(alignment: .leading, spacing: 4) { HStack { Spacer(minLength: 0); marks }; formula }
                }
                if isOpen {
                    TextField("Wolfram", text: Binding(get: { item.wolfram }, set: { value in
                        if value != item.wolfram {
                            change {
                                $0.wolfram = value
                                $0.latex = Self.typed(value, for: $0)
                                $0.grounding = .user
                            }
                        }
                    }), axis: .vertical)
                    .font(.system(size: 11, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.redraw() }
                }
            }
        }
        .opacity(item.isEnabled ? 1 : 0.5)
    }

    private static func typed(_ code: String, for item: ContextItem) -> String {
        let plain = code.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "{", with: "\\{").replacingOccurrences(of: "}", with: "\\}")
        return item.kind == .definition ? "\\text{\(item.symbol.replacingOccurrences(of: "\\", with: "")) = \(plain)}" : "\\text{\(plain)}"
    }

    private func change(_ edit: @escaping (inout ContextItem) -> Void) {
        model.edit { plan in
            if let index = plan.context.firstIndex(where: { $0.id == item.id }) {
                edit(&plan.context[index])
            }
        }
    }
}
