import AppKit
import Charts
import QuodCore
import SwiftUI

struct PlotViewport: Equatable {
    var xMin: Double
    var xMax: Double
    var yMin: Double
    var yMax: Double

    func isValid(logX: Bool, logY: Bool) -> Bool {
        xMin.isFinite && xMax.isFinite && yMin.isFinite && yMax.isFinite
            && xMax > xMin && yMax > yMin
            && (!logX || xMin > 0) && (!logY || yMin > 0)
    }

    var xDomain: ClosedRange<Double> { xMin...xMax }
    var yDomain: ClosedRange<Double> { yMin...yMax }
}

enum PlotChartMath {
    static func visibleBounds(for data: PlotSeriesData, hiddenIDs: Set<Int>) -> PlotViewport {
        let base = PlotViewport(xMin: data.xMin, xMax: data.xMax, yMin: data.yMin, yMax: data.yMax)
        guard !data.isParametric, !hiddenIDs.isEmpty else { return base }
        let visible = data.series.filter { !hiddenIDs.contains($0.id) }
        guard !visible.isEmpty, visible.count < data.series.count else { return base }

        var allY: [Double] = []
        for s in visible {
            for seg in s.segments {
                for pt in seg where pt.y.isFinite && (!data.logY || pt.y > 0) {
                    allY.append(pt.y)
                }
            }
        }
        guard !allY.isEmpty else { return base }
        allY.sort()
        guard let loY = allY.first, let hiY = allY.last else { return base }

        let yMin: Double
        let yMax: Double
        if data.logY {
            guard loY > 0, hiY > 0 else { return base }
            if hiY <= loY {
                (yMin, yMax) = (loY / 2.0, hiY * 2.0)
            } else {
                (yMin, yMax) = (loY / 1.1, hiY * 1.1)
            }
        } else {
            let p2 = percentile(sorted: allY, q: 0.02)
            let p98 = percentile(sorted: allY, q: 0.98)
            let spanR = max(p98 - p2, 1e-12)
            if (hiY - loY) > 20.0 * spanR + 1e-12 {
                (yMin, yMax) = (p2 - 0.08 * spanR, p98 + 0.08 * spanR)
            } else if hiY <= loY {
                let pad = max(abs(loY) * 0.1, 1.0)
                (yMin, yMax) = (loY - pad, hiY + pad)
            } else {
                let pad = 0.04 * (hiY - loY)
                (yMin, yMax) = (loY - pad, hiY + pad)
            }
        }

        let candidate = PlotViewport(xMin: data.xMin, xMax: data.xMax, yMin: yMin, yMax: yMax)
        return candidate.isValid(logX: data.logX, logY: data.logY) ? candidate : base
    }

    static func interpolateLine(
        series: PlotSeriesData.Series,
        atX targetX: Double,
        logX: Bool,
        logY: Bool
    ) -> Double? {
        guard targetX.isFinite, (!logX || targetX > 0) else { return nil }
        for seg in series.segments {
            guard seg.count >= 2,
                  let first = seg.first, let last = seg.last,
                  targetX >= first.x, targetX <= last.x else {
                continue
            }
            if targetX == first.x { return first.y }
            if targetX == last.x { return last.y }

            var low = 0
            var high = seg.count - 1
            while high - low > 1 {
                let mid = (low + high) / 2
                if seg[mid].x <= targetX {
                    low = mid
                } else {
                    high = mid
                }
            }
            let p0 = seg[low]
            let p1 = seg[high]
            guard p1.x > p0.x else { return p0.y }

            let t: Double
            if logX, p0.x > 0, p1.x > 0 {
                let l0 = log10(p0.x)
                let l1 = log10(p1.x)
                let denom = l1 - l0
                t = denom == 0 ? 0 : (log10(targetX) - l0) / denom
            } else {
                t = (targetX - p0.x) / (p1.x - p0.x)
            }

            let y: Double
            if logY, p0.y > 0, p1.y > 0 {
                let ly0 = log10(p0.y)
                let ly1 = log10(p1.y)
                y = pow(10.0, ly0 + t * (ly1 - ly0))
            } else {
                y = p0.y + t * (p1.y - p0.y)
            }
            return y.isFinite && (!logY || y > 0) ? y : nil
        }
        return nil
    }

    static func nearestParametricPoint(
        in series: PlotSeriesData.Series,
        x: Double,
        y: Double,
        viewport: PlotViewport
    ) -> PlotSeriesData.Point? {
        let xSpan = max(viewport.xMax - viewport.xMin, 1e-12)
        let ySpan = max(viewport.yMax - viewport.yMin, 1e-12)
        var best: PlotSeriesData.Point?
        var bestDist = Double.infinity
        for seg in series.segments {
            for pt in seg {
                let dx = (pt.x - x) / xSpan
                let dy = (pt.y - y) / ySpan
                let dist = hypot(dx, dy)
                if dist < bestDist {
                    bestDist = dist
                    best = pt
                }
            }
        }
        return best
    }

    static func zoomViewport(
        from start: (x: Double, y: Double),
        to end: (x: Double, y: Double),
        logX: Bool,
        logY: Bool
    ) -> PlotViewport? {
        let vp = PlotViewport(
            xMin: min(start.x, end.x),
            xMax: max(start.x, end.x),
            yMin: min(start.y, end.y),
            yMax: max(start.y, end.y)
        )
        return vp.isValid(logX: logX, logY: logY) ? vp : nil
    }

    static func formatCoordinate(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let clean = abs(value) < 1e-12 ? 0.0 : value
        if clean == 0 { return "0" }
        let mag = abs(clean)
        if mag < 1e-3 || mag >= 1e4 {
            return String(format: "%.3e", clean)
        }
        return String(format: "%.4g", clean)
    }

    static func formatTick(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let clean = abs(value) < 1e-12 ? 0.0 : value
        if clean == 0 { return "0" }
        let mag = abs(clean)
        if mag < 1e-3 || mag >= 1e4 {
            return String(format: "%.1e", clean)
        }
        return String(format: "%.3g", clean)
    }

    private static func percentile(sorted: [Double], q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let pos = max(0, min(1, q)) * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = min(lo + 1, sorted.count - 1)
        let frac = pos - Double(lo)
        return sorted[lo] + frac * (sorted[hi] - sorted[lo])
    }
}

private struct FlowChipsLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0 && rowWidth + spacing + size.width > maxWidth {
                totalHeight += rowHeight + rowSpacing
                usedWidth = max(usedWidth, rowWidth)
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth += (rowWidth > 0 ? spacing : 0) + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalHeight += rowHeight
        usedWidth = max(usedWidth, rowWidth)
        return CGSize(width: maxWidth.isFinite ? maxWidth : usedWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct PlotInteractiveState: Equatable {
    var customViewport: PlotViewport? = nil
    var zoomHistory: [PlotViewport] = []
    var hiddenSeriesIDs: Set<Int> = []

    var isZoomed: Bool { customViewport != nil }
    var isModified: Bool { customViewport != nil || !hiddenSeriesIDs.isEmpty }

    mutating func resetZoom() {
        customViewport = nil
        zoomHistory.removeAll()
    }

    mutating func resetAll() {
        customViewport = nil
        zoomHistory.removeAll()
        hiddenSeriesIDs.removeAll()
    }

    mutating func sync(with data: PlotSeriesData) {
        customViewport = nil
        zoomHistory.removeAll()
        let validIDs = Set(data.series.map(\.id))
        hiddenSeriesIDs.formIntersection(validIDs)
    }
}

struct InteractivePlotView: View {
    let data: PlotSeriesData
    @Binding var state: PlotInteractiveState
    var isEdited: Bool = false
    var canResetRange: Bool = false
    var onCopyImage: (() -> Void)? = nil
    var onApplyRange: ((Double, Double) -> Void)? = nil
    var onResetRange: (() -> Void)? = nil

    @State private var hoverPoint: CGPoint? = nil
    @State private var dragStart: CGPoint? = nil
    @State private var dragCurrent: CGPoint? = nil

    private static let palette: [Color] = [
        Color(red: 0.169, green: 0.424, blue: 0.690), // #2B6CB0
        Color(red: 0.851, green: 0.467, blue: 0.024), // #D97706
        Color(red: 0.086, green: 0.639, blue: 0.290), // #16A34A
        Color(red: 0.863, green: 0.149, blue: 0.149), // #DC2626
        Color(red: 0.486, green: 0.227, blue: 0.929), // #7C3AED
        Color(red: 0.031, green: 0.569, blue: 0.698), // #0891B2
        Color(red: 0.859, green: 0.153, blue: 0.467), // #DB2777
        Color(red: 0.294, green: 0.333, blue: 0.388), // #4B5563
    ]

    private var defaultViewport: PlotViewport {
        PlotChartMath.visibleBounds(for: data, hiddenIDs: state.hiddenSeriesIDs)
    }

    private var activeViewport: PlotViewport {
        if let customViewport = state.customViewport, customViewport.isValid(logX: data.logX, logY: data.logY) {
            return customViewport
        }
        return defaultViewport
    }

    private var isZoomed: Bool { state.isZoomed }

    private var visibleSeries: [(index: Int, series: PlotSeriesData.Series)] {
        data.series.enumerated().compactMap { index, series in
            state.hiddenSeriesIDs.contains(series.id) ? nil : (index, series)
        }
    }

    /// One unbroken piece of a visible series, with only the points that the axes can show.
    private struct Curve: Identifiable {
        let id: String
        let color: Color
        let points: [PlotSeriesData.Point]
    }

    private func drawnCurves(logX: Bool, logY: Bool) -> [Curve] {
        var curves: [Curve] = []
        for entry in visibleSeries {
            let strokeColor = color(for: entry.index)
            for (index, segment) in entry.series.segments.enumerated() {
                let points = segment.filter { pt in
                    guard pt.x.isFinite, pt.y.isFinite else { return false }
                    if logX && pt.x <= 0 { return false }
                    if logY && pt.y <= 0 { return false }
                    return true
                }
                curves.append(Curve(id: "\(entry.series.id)-\(index)", color: strokeColor, points: points))
            }
        }
        return curves
    }

    // Kept out of `body`: the Swift compiler on GitHub gave up on the chart when all of this was one expression.
    @ChartContentBuilder
    private func curveMarks(_ curve: Curve) -> some ChartContent {
        ForEach(curve.points.indices, id: \.self) { index in
            LineMark(
                x: .value("x", curve.points[index].x),
                y: .value("y", curve.points[index].y),
                series: .value("Segment", curve.id)
            )
            .foregroundStyle(curve.color)
            .lineStyle(StrokeStyle(lineWidth: 1.9))
        }
    }

    private func color(for seriesIndex: Int) -> Color {
        Self.palette[seriesIndex % Self.palette.count]
    }

    private func safeDomain(_ lo: Double, _ hi: Double, isLog: Bool) -> ClosedRange<Double> {
        if lo.isFinite, hi.isFinite, hi > lo, (!isLog || lo > 0) {
            return lo...hi
        }
        return isLog ? 1e-3...10.0 : -1.0...1.0
    }

    var body: some View {
        let vp = activeViewport
        let effectiveLogX = data.logX && vp.xMin > 0
        let effectiveLogY = data.logY && vp.yMin > 0
        let xDomain = safeDomain(vp.xMin, vp.xMax, isLog: effectiveLogX)
        let yDomain = safeDomain(vp.yMin, vp.yMax, isLog: effectiveLogY)
        let curves = drawnCurves(logX: effectiveLogX, logY: effectiveLogY)

        VStack(alignment: .leading, spacing: 6) {
            readoutBar(viewport: vp, effectiveLogX: effectiveLogX, effectiveLogY: effectiveLogY)

            HStack(spacing: 4) {
                if data.isParametric && (!data.yLatex.isEmpty || !data.yLabel.isEmpty) {
                    axisLabelView(label: data.yLabel, latex: data.yLatex)
                        .rotationEffect(.degrees(-90))
                        .fixedSize()
                        .frame(width: 18)
                }

                Chart {
                    ForEach(curves) { curve in
                        curveMarks(curve)
                    }
                }
                .chartXScale(domain: xDomain, type: effectiveLogX ? .log : .linear)
                .chartYScale(domain: yDomain, type: effectiveLogY ? .log : .linear)
                .chartLegend(.hidden)
                .chartPlotStyle { content in
                    content
                        .clipped()
                        .background(Color.white)
                        .border(Color(white: 0.72), width: 0.75)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                            .foregroundStyle(Color(white: 0.85))
                        AxisTick(stroke: StrokeStyle(lineWidth: 0.6))
                            .foregroundStyle(Color(white: 0.45))
                        AxisValueLabel {
                            if let num = value.as(Double.self) {
                                Text(PlotChartMath.formatTick(num))
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(Color(white: 0.25))
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                            .foregroundStyle(Color(white: 0.85))
                        AxisTick(stroke: StrokeStyle(lineWidth: 0.6))
                            .foregroundStyle(Color(white: 0.45))
                        AxisValueLabel {
                            if let num = value.as(Double.self) {
                                Text(PlotChartMath.formatTick(num))
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(Color(white: 0.25))
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        chartInteractionLayer(
                            proxy: proxy,
                            geo: geo,
                            viewport: vp,
                            effectiveLogX: effectiveLogX,
                            effectiveLogY: effectiveLogY
                        )
                    }
                }
                .frame(height: 256)
            }

            if !data.xLatex.isEmpty || !data.xLabel.isEmpty {
                HStack {
                    Spacer()
                    axisLabelView(label: data.xLabel, latex: data.xLatex)
                    Spacer()
                }
            }

            legendView
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(.white, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(white: 0.88), lineWidth: 0.5))
        .environment(\.colorScheme, .light)
        .opacity(isEdited ? 0.6 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(data.isParametric ? "Interactive parametric plot" : "Interactive line plot")
        .contextMenu {
            if isZoomed || canResetRange {
                Button("Reset Zoom") { resetZoom() }
            }
            if let onCopyImage {
                Button("Copy Image") { onCopyImage() }
            }
        }
        .onChange(of: data) { _, _ in
            hoverPoint = nil
            dragStart = nil
            dragCurrent = nil
        }
    }

    @ViewBuilder
    private func readoutBar(viewport: PlotViewport, effectiveLogX: Bool, effectiveLogY: Bool) -> some View {
        HStack(spacing: 8) {
            if let hoverPoint {
                // Hover readout uses normalized state set by the overlay layer; when unavailable show hint.
                readoutContent(viewport: viewport, effectiveLogX: effectiveLogX, effectiveLogY: effectiveLogY, hover: hoverPoint)
            } else {
                Text("Hover to inspect · Drag to zoom · Double-click to reset")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(white: 0.45))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isZoomed || canResetRange {
                HStack(spacing: 4) {
                    if !state.zoomHistory.isEmpty {
                        Button {
                            stepBackZoom()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.mini)
                        .accessibilityLabel("Previous zoom")
                        .help("Previous zoom")
                    }
                    Button {
                        resetZoom()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.mini)
                    .accessibilityLabel("Reset zoom")
                    .help("Reset zoom")
                    if isZoomed, !data.isParametric, let onApplyRange {
                        Button("Resample") {
                            onApplyRange(viewport.xMin, viewport.xMax)
                        }
                        .controlSize(.mini)
                        .help("Redraw this zoomed X range at full resolution")
                    }
                }
            }
        }
        .frame(minHeight: 22)
    }

    @ViewBuilder
    private func readoutContent(viewport: PlotViewport, effectiveLogX: Bool, effectiveLogY: Bool, hover: CGPoint) -> some View {
        // `hover` stores normalized coordinates inside the plot area (0...1, with y=0 at top).
        let nx = max(0, min(1, hover.x))
        let ny = max(0, min(1, hover.y))
        let xVal: Double = if effectiveLogX {
            pow(10.0, log10(viewport.xMin) + nx * (log10(viewport.xMax) - log10(viewport.xMin)))
        } else {
            viewport.xMin + nx * (viewport.xMax - viewport.xMin)
        }
        let yVal: Double = if effectiveLogY {
            pow(10.0, log10(viewport.yMax) - ny * (log10(viewport.yMax) - log10(viewport.yMin)))
        } else {
            viewport.yMax - ny * (viewport.yMax - viewport.yMin)
        }

        if data.isParametric {
            if let first = visibleSeries.first?.series,
               let pt = PlotChartMath.nearestParametricPoint(in: first, x: xVal, y: yVal, viewport: viewport) {
                HStack(spacing: 10) {
                    if let t = pt.t {
                        Text("\(data.parameterLabel.isEmpty ? "t" : data.parameterLabel) = \(PlotChartMath.formatCoordinate(t))")
                    }
                    Text("\(data.xLabel.isEmpty ? "x" : data.xLabel) = \(PlotChartMath.formatCoordinate(pt.x))")
                    Text("\(data.yLabel.isEmpty ? "y" : data.yLabel) = \(PlotChartMath.formatCoordinate(pt.y))")
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color(white: 0.15))
                .lineLimit(1)
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Text("\(data.xLabel.isEmpty ? "x" : data.xLabel) = \(PlotChartMath.formatCoordinate(xVal))")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color(white: 0.15))
                    ForEach(visibleSeries, id: \.series.id) { entry in
                        if let y = PlotChartMath.interpolateLine(series: entry.series, atX: xVal, logX: effectiveLogX, logY: effectiveLogY) {
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(color(for: entry.index))
                                    .frame(width: 6, height: 6)
                                if visibleSeries.count > 1 {
                                    Text(shortPlainLabel(entry.series.label))
                                        .font(.system(size: 10))
                                        .foregroundStyle(Color(white: 0.35))
                                }
                                Text(PlotChartMath.formatCoordinate(y))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(Color(white: 0.15))
                            }
                        }
                    }
                }
            }
        }
    }

    private func shortPlainLabel(_ label: String) -> String {
        if label.count <= 14 { return "\(label):" }
        return "\(label.prefix(12))…:"
    }

    @ViewBuilder
    private func chartInteractionLayer(
        proxy: ChartProxy,
        geo: GeometryProxy,
        viewport: PlotViewport,
        effectiveLogX: Bool,
        effectiveLogY: Bool
    ) -> some View {
        let plotFrame = proxy.plotFrame.map { geo[$0] } ?? .zero

        ZStack {
            Canvas { context, _ in
                guard plotFrame.width > 0, plotFrame.height > 0 else { return }
                context.clip(to: Path(plotFrame))

                // Crosshair + snapped highlight dots
                if let hoverPoint, dragStart == nil {
                    let cx = plotFrame.minX + hoverPoint.x * plotFrame.width
                    let cy = plotFrame.minY + hoverPoint.y * plotFrame.height
                    let dash = StrokeStyle(lineWidth: 0.8, dash: [3, 3])
                    let lineColor = Color(white: 0.35).opacity(0.65)

                    var vLine = Path()
                    vLine.move(to: CGPoint(x: cx, y: plotFrame.minY))
                    vLine.addLine(to: CGPoint(x: cx, y: plotFrame.maxY))
                    context.stroke(vLine, with: .color(lineColor), style: dash)

                    if data.isParametric {
                        if let xVal = proxy.value(atX: cx - plotFrame.minX, as: Double.self),
                           let yVal = proxy.value(atY: cy - plotFrame.minY, as: Double.self),
                           let first = visibleSeries.first,
                           let snapped = PlotChartMath.nearestParametricPoint(in: first.series, x: xVal, y: yVal, viewport: viewport),
                           let sx = proxy.position(forX: snapped.x),
                           let sy = proxy.position(forY: snapped.y) {
                            let pt = CGPoint(x: plotFrame.minX + sx, y: plotFrame.minY + sy)
                            var hLine = Path()
                            hLine.move(to: CGPoint(x: plotFrame.minX, y: pt.y))
                            hLine.addLine(to: CGPoint(x: plotFrame.maxX, y: pt.y))
                            context.stroke(hLine, with: .color(lineColor), style: dash)
                            drawHighlightDot(in: &context, at: pt, color: color(for: first.index))
                        }
                    } else if let xVal = proxy.value(atX: cx - plotFrame.minX, as: Double.self) {
                        for entry in visibleSeries {
                            if let yVal = PlotChartMath.interpolateLine(series: entry.series, atX: xVal, logX: effectiveLogX, logY: effectiveLogY),
                               yVal >= viewport.yMin, yVal <= viewport.yMax,
                               (!effectiveLogY || yVal > 0),
                               let sy = proxy.position(forY: yVal) {
                                let pt = CGPoint(x: cx, y: plotFrame.minY + sy)
                                drawHighlightDot(in: &context, at: pt, color: color(for: entry.index))
                            }
                        }
                    }
                }

                // Drag-zoom selection rectangle
                if let start = dragStart, let current = dragCurrent {
                    let rx0 = max(min(start.x, current.x), plotFrame.minX)
                    let rx1 = min(max(start.x, current.x), plotFrame.maxX)
                    let ry0 = max(min(start.y, current.y), plotFrame.minY)
                    let ry1 = min(max(start.y, current.y), plotFrame.maxY)
                    if rx1 > rx0, ry1 > ry0 {
                        let rect = CGRect(x: rx0, y: ry0, width: rx1 - rx0, height: ry1 - ry0)
                        context.fill(Path(rect), with: .color(Color.accentColor.opacity(0.14)))
                        context.stroke(Path(rect), with: .color(Color.accentColor.opacity(0.85)), lineWidth: 1.0)
                    }
                }
            }
            .allowsHitTesting(false)

            if visibleSeries.isEmpty {
                VStack(spacing: 6) {
                    Text("All curves hidden")
                        .font(.callout)
                        .foregroundStyle(Color(white: 0.4))
                    Button("Show All") { state.hiddenSeriesIDs.removeAll() }
                        .controlSize(.small)
                }
                .padding(12)
                .background(.white.opacity(0.92), in: .rect(cornerRadius: 6))
                .position(x: plotFrame.midX, y: plotFrame.midY)
            }

            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        guard plotFrame.width > 0, plotFrame.height > 0, plotFrame.contains(location) else {
                            hoverPoint = nil
                            return
                        }
                        hoverPoint = CGPoint(
                            x: (location.x - plotFrame.minX) / plotFrame.width,
                            y: (location.y - plotFrame.minY) / plotFrame.height
                        )
                    case .ended:
                        hoverPoint = nil
                    }
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .local)
                        .onChanged { value in
                            guard plotFrame.width > 0, plotFrame.height > 0 else { return }
                            if dragStart == nil {
                                guard plotFrame.contains(value.startLocation) else { return }
                                dragStart = value.startLocation
                            }
                            dragCurrent = value.location
                        }
                        .onEnded { value in
                            defer {
                                dragStart = nil
                                dragCurrent = nil
                            }
                            guard let start = dragStart, plotFrame.width > 0, plotFrame.height > 0 else { return }
                            let end = value.location
                            let minX = max(min(start.x, end.x), plotFrame.minX) - plotFrame.minX
                            let maxX = min(max(start.x, end.x), plotFrame.maxX) - plotFrame.minX
                            let minY = max(min(start.y, end.y), plotFrame.minY) - plotFrame.minY
                            let maxY = min(max(start.y, end.y), plotFrame.maxY) - plotFrame.minY
                            guard (maxX - minX) >= 6, (maxY - minY) >= 6 else { return }

                            guard let x0 = proxy.value(atX: minX, as: Double.self),
                                  let x1 = proxy.value(atX: maxX, as: Double.self),
                                  let y0 = proxy.value(atY: maxY, as: Double.self),
                                  let y1 = proxy.value(atY: minY, as: Double.self),
                                  let next = PlotChartMath.zoomViewport(
                                      from: (x: x0, y: y0),
                                      to: (x: x1, y: y1),
                                      logX: effectiveLogX,
                                      logY: effectiveLogY
                                  ) else {
                                return
                            }
                            state.zoomHistory.append(viewport)
                            state.customViewport = next
                        }
                )
                .onTapGesture(count: 2) {
                    resetZoom()
                }
        }
    }

    private func drawHighlightDot(in context: inout GraphicsContext, at pt: CGPoint, color: Color) {
        let outer = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
        let inner = CGRect(x: pt.x - 3.0, y: pt.y - 3.0, width: 6, height: 6)
        context.fill(Path(ellipseIn: outer), with: .color(.white))
        context.fill(Path(ellipseIn: inner), with: .color(color))
    }

    @ViewBuilder
    private func axisLabelView(label: String, latex: String) -> some View {
        if !latex.isEmpty {
            MathText("$\(latex)$", size: 11.5)
                .foregroundStyle(Color(white: 0.2))
        } else {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color(white: 0.2))
        }
    }

    @ViewBuilder
    private var legendView: some View {
        if data.isParametric {
            HStack(spacing: 6) {
                Circle()
                    .fill(color(for: 0))
                    .frame(width: 7, height: 7)
                if !data.parameterLatex.isEmpty {
                    MathText("Parameter: $\(data.parameterLatex)$", size: 10.5)
                        .foregroundStyle(Color(white: 0.35))
                } else if !data.parameterLabel.isEmpty {
                    Text("Parameter: \(data.parameterLabel)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(white: 0.35))
                }
            }
        } else if !data.series.isEmpty {
            FlowChipsLayout(spacing: 6, rowSpacing: 4) {
                ForEach(Array(data.series.enumerated()), id: \.element.id) { index, series in
                    let isHidden = state.hiddenSeriesIDs.contains(series.id)
                    let chipColor = color(for: index)
                    Button {
                        toggleSeries(series.id)
                    } label: {
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(isHidden ? Color(white: 0.72) : chipColor)
                                .frame(width: 12, height: 2.5)
                            if !series.latex.isEmpty {
                                MathText("$\(series.latex)$", size: 10.5)
                                    .foregroundStyle(isHidden ? Color(white: 0.55) : Color(white: 0.15))
                            } else {
                                Text(series.label)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(isHidden ? Color(white: 0.55) : Color(white: 0.15))
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isHidden ? Color(white: 0.96) : chipColor.opacity(0.09))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(isHidden ? Color(white: 0.85) : chipColor.opacity(0.35), lineWidth: 0.7)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isHidden ? "Hidden" : "Shown")
                    .help(data.series.count > 1 ? "Click to toggle · Option-click to isolate" : "Click to toggle curve")
                    .contextMenu {
                        Button("Show Only This") {
                            isolateSeries(series.id)
                        }
                        Button("Show All Curves") {
                            state.hiddenSeriesIDs.removeAll()
                        }
                    }
                }
            }
        }
    }

    private func toggleSeries(_ id: Int) {
        if NSEvent.modifierFlags.contains(.option), data.series.count > 1 {
            isolateSeries(id)
            return
        }
        if state.hiddenSeriesIDs.contains(id) {
            state.hiddenSeriesIDs.remove(id)
        } else {
            state.hiddenSeriesIDs.insert(id)
        }
    }

    private func isolateSeries(_ id: Int) {
        let others = Set(data.series.map(\.id)).subtracting([id])
        if state.hiddenSeriesIDs == others {
            state.hiddenSeriesIDs.removeAll()
        } else {
            state.hiddenSeriesIDs = others
        }
    }

    private func stepBackZoom() {
        state.customViewport = state.zoomHistory.popLast()
    }

    private func resetZoom() {
        state.resetZoom()
        if canResetRange {
            onResetRange?()
        }
    }
}
