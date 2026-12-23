import AppKit
import SwiftUI

/// A formula set as maths; as typed when it uses something the typesetter doesn't know.
struct FormulaView: View {
    let tex: String
    var size: CGFloat = 16
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let formula = MathFormula(tex, size: size, display: true, textFont: CTFontCreateUIFontForLanguage(.system, size, nil)!) {
                // A formula wider than the window is set smaller, and only one that still doesn't fit has to be scrolled.
                ViewThatFits(in: .horizontal) {
                    drawn(formula, 1)
                    drawn(formula, 0.85)
                    drawn(formula, 0.7)
                    ScrollView(.horizontal) { drawn(formula, 0.7) }.scrollIndicators(.visible)
                }
                .accessibilityElement()
                .accessibilityLabel(MathFormula.spoken(tex) ?? tex)
            } else {
                Text(tex).font(.system(size: size - 4, design: .monospaced)).textSelection(.enabled)
            }
        }
        .contextMenu {
            Button("Copy LaTeX") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tex, forType: .string)
            }
        }
    }

    private func drawn(_ formula: MathFormula, _ scale: CGFloat) -> some View {
        Canvas { context, _ in
            context.withCGContext { cg in
                formula.draw(in: cg, at: CGPoint(x: 1, y: formula.ascent * scale + 2), color: scheme == .dark ? .white : .black, scale: scale)
            }
        }
        .frame(width: formula.width * scale + 2, height: (formula.ascent + formula.descent) * scale + 4)
    }
}

/// Words with $formulas$ among them.
struct MathText: View {
    let source: String
    var size: CGFloat = 12
    init(_ source: String, size: CGFloat = 12) { (self.source, self.size) = (source, size) }

    var body: some View {
        text.font(.system(size: size)).fixedSize(horizontal: false, vertical: true).accessibilityLabel(MathRun.spoken(source))
    }

    private var text: Text {
        let whole = source as NSString
        var (result, position) = (Text(""), 0)
        for run in MathRun.find(in: whole) {
            result = result + Text(whole.substring(with: NSRange(location: position, length: run.range.location - position)))
            result = result + (Self.image(run.source, size: size + 1.5).map { Text(Image(nsImage: $0.image)).baselineOffset(-$0.descent) } ?? Text(run.source).monospaced())
            position = NSMaxRange(run.range)
        }
        return result + Text(whole.substring(from: position))
    }

    private static func image(_ tex: String, size: CGFloat) -> (image: NSImage, descent: CGFloat)? {
        guard let formula = MathFormula(tex, size: size, display: false, textFont: CTFontCreateUIFontForLanguage(.system, size, nil)!) else { return nil }
        let extent = CGSize(width: ceil(formula.width) + 1, height: ceil(formula.ascent + formula.descent) + 2)
        let image = NSImage(size: extent, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            formula.draw(in: context, at: CGPoint(x: 0.5, y: formula.ascent + 1), color: .black)
            return true
        }
        image.isTemplate = true
        return (image, formula.descent + 1)
    }
}
