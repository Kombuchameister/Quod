import AppKit

/// A page to try the first check on: a real PDF, so that finding the paper and reading its text are tried as well.
@MainActor
enum SamplePage {
    static let title = "Quod Sample Page"
    static let holds = #"\int_0^\infty t\,\lambda e^{-\lambda t}\,dt = \frac{1}{\lambda}"#
    static let fails = #"\int_0^\infty t^2\,\lambda e^{-\lambda t}\,dt = \frac{1}{\lambda^2}"#

    static var url: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return support.appending(path: "Quod/\(title).pdf")
    }

    static func open() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try write(to: url, shortcut: Shortcut.current(.check).title)
        guard NSWorkspace.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
    }

    static func write(to url: URL, shortcut: String) throws {
        let page = CGSize(width: 595, height: 842), margin: CGFloat = 72
        var box = CGRect(origin: .zero, size: page)
        guard let context = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        // Text and formulas are both set from the top down.
        context.translateBy(x: 0, y: page.height)
        context.scaleBy(x: 1, y: -1)
        let before = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = before }
        var y = margin

        func say(_ text: String, size: CGFloat = 12, bold: Bool = false, color: NSColor = .black, gap: CGFloat = 12) {
            let font = NSFont(name: bold ? "Times-Bold" : "Times-Roman", size: size) ?? .systemFont(ofSize: size)
            let set = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            let room = CGSize(width: page.width - 2 * margin, height: .greatestFiniteMagnitude)
            let height = ceil(set.boundingRect(with: room, options: [.usesLineFragmentOrigin]).height)
            set.draw(with: CGRect(x: margin, y: y, width: room.width, height: height), options: [.usesLineFragmentOrigin])
            y += height + gap
        }
        func show(_ tex: String, _ number: Int) {
            guard let formula = MathFormula(tex, size: 17, display: true, textFont: CTFontCreateWithName("Times-Roman" as CFString, 17, nil)) else { return }
            y += 8
            formula.draw(in: context, at: CGPoint(x: (page.width - formula.width) / 2, y: y + formula.ascent), color: .black)
            let mark = NSAttributedString(string: "(\(number))", attributes: [.font: NSFont(name: "Times-Roman", size: 12) ?? .systemFont(ofSize: 12), .foregroundColor: NSColor.black])
            mark.draw(at: CGPoint(x: page.width - margin - mark.size().width, y: y + formula.ascent - 11))
            y += formula.ascent + formula.descent + 20
        }

        say(title, size: 20, bold: true, gap: 6)
        say("Press \(shortcut) and drag over equation (1), without its number. Then try equation (2).", color: .darkGray, gap: 28)
        say("The lifetime of a particle", size: 14, bold: true, gap: 8)
        say("A particle decays at a constant rate λ, where λ > 0 is a real number. Its lifetime t has the probability density p(t) = λ exp(−λt) for t ≥ 0. The mean lifetime is")
        show(holds, 1)
        say("The mean of the squared lifetime is")
        show(fails, 2)
        say("What to expect", size: 14, bold: true, gap: 8)
        say("Equation (1) holds. Quod needs λ > 0 for it and finds that on this page. Equation (2) is wrong on purpose: the right side should be twice as large.")
        context.endPDFPage()
        context.closePDF()
    }
}
