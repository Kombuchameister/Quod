import AppKit
import CoreImage
import PDFKit
import QuodCore

/// Draws the trailer frame by frame: a made desktop, the paper in a window, and the app's own panels as they were captured. Nothing is recorded from a screen.
@MainActor final class Film {
    let W = 1920, H = 1080, fps = 60.0
    let screen = CGSize(width: 1600, height: 900)
    var cache: [String: CGImage] = [:]
    let paperRect = CGRect(x: 330, y: 52, width: 800, height: 752)
    let bar: CGFloat = 52, pageWidth: CGFloat = 720, pageHeight: CGFloat = 1018.3
    lazy var pages: [CGImage] = {
        let doc = PDFDocument(url: demoDir.appending(path: "resonance-and-ripples.pdf"))!
        return (0..<2).map { i in
            let page = doc.page(at: i)!, s: CGFloat = 3, b = page.bounds(for: .mediaBox)
            let c = Self.bitmap(Int(pageWidth * s), Int(pageHeight * s))
            c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
            c.scaleBy(x: pageWidth * s / b.width, y: pageHeight * s / b.height)
            page.draw(with: .mediaBox, to: c); return c.makeImage()!
        }
    }()
    lazy var desktop = makeDesktop()
    lazy var blurred: CGImage = {
        let image = CIImage(cgImage: desktop).clampedToExtent().applyingGaussianBlur(sigma: 40).cropped(to: CGRect(x: 0, y: 0, width: 3200, height: 1800))
        return CIContext().createCGImage(image, from: image.extent)!
    }()
    lazy var icon = NSImage(contentsOf: demoDir.appending(path: "AppIcon.icns"))!
    let overlay = SelectionView(frame: CGRect(x: 0, y: 0, width: 1600, height: 900))
    lazy var holder: NSWindow = {
        let w = NSWindow(contentRect: overlay.frame, styleMask: .borderless, backing: .buffered, defer: true)
        w.contentView = overlay; return w
    }()

    // MARK: The script

    struct Shot { var name: String, start: Double, plot: Bool, close: Double }
    static let shots = [Shot(name: "wrong", start: 6.4, plot: false, close: 19.4), Shot(name: "verified", start: 20.0, plot: false, close: 31.6),
                        Shot(name: "line", start: 32.2, plot: true, close: 47.2), Shot(name: "surface", start: 47.8, plot: true, close: 60.4)]
    static let done = 5.1, endCard = 60.9
    static let total = 65.5
    let captions: [(String, Double, Double)] = [
        ("You are reading a paper, and one step looks doubtful.", 3.2, 6.2),
        ("Press ⌃⌥Q and drag over the equation.", 6.5, 9.0),
        ("Quod reads the definitions from the rest of the paper.", 9.2, 11.4),
        ("It does not hold: the paper is off by a factor of 2.", 11.8, 15.2),
        ("Every assumption links to the page it came from.", 15.5, 19.2),
        ("Check the next one.", 20.1, 22.4),
        ("Proved by Wolfram, not by a language model.", 25.4, 28.0),
        ("The exact code that ran is one click away.", 28.4, 31.4),
        ("Press ⌃⌥P to plot a formula instead.", 32.3, 35.0),
        ("The values come from the paper.", 37.6, 40.2),
        ("Change one, and the curve is redrawn.", 40.6, 46.9),
        ("Quod picks the kind of plot that fits.", 53.2, 55.4),
        ("Switch to contours or a density plot in one click.", 55.7, 60.2),
    ]

    func selection(_ n: String) -> CGRect {
        let b = boxes[n]!
        return CGRect(x: paperRect.minX + 40 + b[0] * pageWidth, y: 28 + b[1] * pageHeight, width: b[2] * pageWidth, height: b[3] * pageHeight)
    }
    func panel(_ s: Shot) -> CGRect {
        let spot = selection(s.name), size = CGSize(width: s.plot ? 540 : 500, height: 760)
        // The app's own rule for where its panel goes; it counts from the bottom.
        let o = ResultPanel.origin(size: size, beside: CGRect(x: spot.minX, y: 900 - spot.maxY, width: spot.width, height: spot.height), in: CGRect(x: 0, y: 82, width: 1600, height: 790))
        return CGRect(x: o.x, y: 900 - o.y - size.height, width: size.width, height: size.height)
    }
    func ease(_ t: Double, _ a: Double, _ b: Double) -> CGFloat { let x = min(max((t - a) / (b - a), 0), 1); return CGFloat(x * x * x * (x * (x * 6 - 15) + 10)) }
    func track(_ t: Double, _ keys: [(Double, Double, CGFloat)], from: CGFloat) -> CGFloat { keys.reduce(from) { $0 + ($1.2 - $0) * ease(t, $1.0, $1.1) } }

    /// Which captured picture the panel shows, and how far it is scrolled.
    func state(_ s: Shot, _ t: Double) -> (String, CGFloat) {
        let u = t - s.start
        if u < Self.done { return ("w\(u < 2.65 ? 0 : u < 2.85 ? 1 : u < 3.05 ? 2 : u < 4.6 ? 3 : 4)", 0) }
        switch s.name {
        case "wrong": return ("done", track(t, [(15.2, 16.5, 432)], from: 0))
        case "verified": return ("done", track(t, [(28.0, 29.3, 418)], from: 0))
        case "line":
            let file = t < 42.0 ? "done" : t < 43.4 ? "e\(max(1, Int((ease(t, 42.0, 43.4) * 20).rounded(.up))))" : t < 43.5 ? "e20" : t < 44.1 ? "r0" : "fresh"
            return (file, track(t, [(40.4, 41.5, 292), (44.4, 45.4, 0)], from: 0))
        default: return (t < 56.2 ? "done" : t < 56.8 ? "r0" : t < 58.4 ? "contour" : t < 59.0 ? "r1" : "density", 0)
        }
    }

    func pointer(_ t: Double) -> CGPoint {
        var keys: [(Double, Double, CGPoint)] = []
        for s in Self.shots {
            let r = selection(s.name).insetBy(dx: 0, dy: 0), p = panel(s)
            keys += [(s.start + 0.1, s.start + 1.2, r.origin), (s.start + 1.35, s.start + 2.25, CGPoint(x: r.maxX, y: r.maxY))]
            switch s.name {
            case "wrong": keys.append((14.4, 15.1, CGPoint(x: p.midX + 60, y: p.minY + 430)))
            case "verified": keys.append((27.2, 27.9, CGPoint(x: p.midX + 60, y: p.minY + 430)))
            case "line":
                let y = p.minY + 936 - 292
                keys += [(39.6, 40.3, CGPoint(x: p.midX, y: y - 90)), (41.4, 41.9, CGPoint(x: p.minX + 191, y: y)), (42.0, 43.4, CGPoint(x: p.minX + 113, y: y)), (44.6, 45.4, CGPoint(x: p.minX + 330, y: y + 40))]
            default: keys += [(55.3, 56.1, CGPoint(x: p.minX + 268, y: p.minY + 113)), (57.7, 58.3, CGPoint(x: p.minX + 440, y: p.minY + 113)), (58.8, 59.5, CGPoint(x: p.maxX + 40, y: p.minY + 230))]
            }
        }
        let start = CGPoint(x: 1010, y: 640)
        return CGPoint(x: track(t, keys.map { ($0.0, $0.1, $0.2.x) }, from: start.x), y: track(t, keys.map { ($0.0, $0.1, $0.2.y) }, from: start.y))
    }

    /// Where the camera looks: its centre and how close it is.
    func camera(_ t: Double) -> (CGFloat, CGFloat, CGFloat) {
        var keys: [(Double, Double, CGFloat, CGFloat, CGFloat)] = [(3.0, 5.6, 760, 440, 1.12)]
        for s in Self.shots {
            let r = selection(s.name), p = panel(s), d = s.start + Self.done
            keys.append((s.start + 0.2, s.start + 1.4, r.midX + 60, r.midY, 1.5))
            keys.append((s.start + 2.2, s.start + 3.1, (r.minX + p.maxX) / 2 - 10, 336, 1.5))
            switch s.name {
            case "wrong": keys += [(d + 0.1, d + 1.3, p.midX - 70, 332, 1.55), (15.0, 16.4, p.midX - 40, 420, 1.6)]
            case "verified": keys += [(d + 0.1, d + 1.3, p.midX - 70, 332, 1.55), (27.8, 29.2, p.midX - 40, 470, 1.6)]
            case "line": keys += [(d + 0.1, d + 1.3, p.midX - 50, 332, 1.55), (40.2, 41.5, p.midX - 50, 530, 1.55), (44.3, 45.5, p.midX - 50, 332, 1.55)]
            default: keys += [(d + 0.1, d + 1.4, p.midX - 40, 386, 1.3)]
            }
            keys.append((s.close - 0.1, s.close + 0.9, 760, 440, 1.12))
        }
        func along(_ i: Int) -> CGFloat { track(t, keys.map { ($0.0, $0.1, i == 0 ? $0.2 : i == 1 ? $0.3 : $0.4) }, from: i == 0 ? 800 : i == 1 ? 450 : 1) }
        let z = along(2), hw = 800 / z, hh = 450 / z
        return (min(max(along(0), hw), 1600 - hw), min(max(along(1), hh), 900 - hh), z)
    }

    // MARK: Drawing

    static func bitmap(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    }
    func put(_ c: CGContext, _ image: CGImage, _ r: CGRect) {
        c.saveGState(); c.translateBy(x: r.minX, y: r.maxY); c.scaleBy(x: 1, y: -1); c.draw(image, in: CGRect(origin: .zero, size: r.size)); c.restoreGState()
    }
    func words(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }
    func write(_ s: NSAttributedString, centre x: CGFloat, middle y: CGFloat) { let z = s.size(); s.draw(at: CGPoint(x: x - z.width / 2, y: y - z.height / 2)) }
    func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .regular) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: [color])))!
    }
    func put(_ i: NSImage, centre x: CGFloat, middle y: CGFloat, alpha: CGFloat = 1) {
        i.draw(in: CGRect(x: x - i.size.width / 2, y: y - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }
    func using(_ c: CGContext, _ work: () -> Void) {
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true); work(); NSGraphicsContext.restoreGraphicsState()
    }
    func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }

    func makeDesktop() -> CGImage {
        let c = Self.bitmap(3200, 1800)
        c.translateBy(x: 0, y: 1800); c.scaleBy(x: 2, y: -2)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func hex(_ v: Int, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a) }
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [hex(0x101B3D), hex(0x2B3A78), hex(0x7A5AA0), hex(0xE39A86)] as CFArray, locations: [0, 0.4, 0.75, 1])!,
                             start: CGPoint(x: 300, y: 0), end: CGPoint(x: 1100, y: 900), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // Waves, one behind the other.
        for (i, colour) in [hex(0x6F66B8, 0.35), hex(0x4A58B0, 0.45), hex(0x2A3F94, 0.55), hex(0x18296B, 0.7), hex(0x0E1A47, 0.85)].enumerated() {
            let path = CGMutablePath(), k = Double(i)
            path.move(to: CGPoint(x: 0, y: 900))
            for x in stride(from: 0.0, through: 1600, by: 4) { path.addLine(to: CGPoint(x: x, y: 470 + k * 82 + sin(x / (260 + k * 30) + k * 1.7) * (62 - k * 6) + sin(x / 610 + k) * 40)) }
            path.addLine(to: CGPoint(x: 1600, y: 900)); path.closeSubpath()
            c.addPath(path); c.setFillColor(colour); c.fillPath()
        }
        using(c) {
            c.setFillColor(CGColor(gray: 0, alpha: 0.28)); c.fill(CGRect(x: 0, y: 0, width: 1600, height: 28))
            put(symbol("apple.logo", 14, .white, weight: .medium), centre: 26, middle: 13.5)
            var x: CGFloat = 48
            for (i, item) in ["Preview", "File", "Edit", "View", "Go", "Tools", "Window", "Help"].enumerated() {
                let s = words(item, 13, i == 0 ? .bold : .medium, .white); s.draw(at: CGPoint(x: x, y: 14 - s.size().height / 2)); x += s.size().width + 20
            }
            let clock = words("Fri 25 Dec  9:41", 13, .medium, .white); clock.draw(at: CGPoint(x: 1584 - clock.size().width, y: 14 - clock.size().height / 2))
            x = 1584 - clock.size().width - 24
            for name in ["switch.2", "wifi", "battery.100percent"] { put(symbol(name, 13, .white, weight: .medium), centre: x, middle: 14); x -= 34 }
            // The app's own menu bar mark, in white.
            let mark = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
                QuodApp.menuBarImage.draw(in: r); NSColor.white.set(); r.fill(using: .sourceAtop); return true
            }
            put(mark, centre: x, middle: 14)
            let apps = ["/System/Library/CoreServices/Finder.app", "/System/Cryptexes/App/System/Applications/Safari.app", "/System/Applications/Mail.app", "/System/Applications/Notes.app",
                        "/System/Applications/Preview.app", "/System/Applications/Calculator.app", "/System/Applications/Books.app", "/System/Applications/System Settings.app"].filter { FileManager.default.fileExists(atPath: $0) }
            let tile: CGFloat = 52, gap: CGFloat = 8, width = CGFloat(apps.count) * (tile + gap) + gap + 6
            let dock = CGRect(x: 800 - width / 2, y: 822, width: width, height: 68)
            c.addPath(rounded(dock, 20)); c.setFillColor(CGColor(gray: 1, alpha: 0.2)); c.fillPath()
            c.addPath(rounded(dock.insetBy(dx: 0.5, dy: 0.5), 20)); c.setStrokeColor(CGColor(gray: 1, alpha: 0.28)); c.setLineWidth(1); c.strokePath()
            for (i, app) in apps.enumerated() {
                let r = CGRect(x: dock.minX + gap + 3 + CGFloat(i) * (tile + gap), y: dock.minY + 7, width: tile, height: tile)
                NSWorkspace.shared.icon(forFile: app).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                if app.contains("Preview") || app.contains("Finder") { c.setFillColor(CGColor(gray: 1, alpha: 0.8)); c.fillEllipse(in: CGRect(x: r.midX - 2, y: r.maxY + 2, width: 4, height: 4)) }
            }
        }
        return c.makeImage()!
    }

    func paperWindow(_ c: CGContext, _ t: Double) {
        let r = paperRect
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: CGColor(gray: 0, alpha: 0.5)); c.addPath(rounded(r, 12)); c.setFillColor(CGColor(gray: 0.9, alpha: 1)); c.fillPath(); c.restoreGState()
        c.saveGState(); c.addPath(rounded(r, 12)); c.clip()
        c.setFillColor(CGColor(gray: 0.86, alpha: 1)); c.fill(r)
        let scroll = track(t, [(4.0, 5.9, 1124)], from: 0), top = r.minY + bar
        for (i, page) in pages.enumerated() { put(c, page, CGRect(x: r.minX + 40, y: top + (i == 0 ? 16 : 1048) - scroll, width: pageWidth, height: pageHeight)) }
        c.setFillColor(CGColor(gray: 0.965, alpha: 1)); c.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: bar))
        c.setFillColor(CGColor(gray: 0.8, alpha: 1)); c.fill(CGRect(x: r.minX, y: r.minY + bar - 0.5, width: r.width, height: 0.5))
        for (i, v) in [(1.0, 0.37, 0.34), (1.0, 0.74, 0.18), (0.16, 0.79, 0.25)].enumerated() {
            c.setFillColor(CGColor(srgbRed: v.0, green: v.1, blue: v.2, alpha: 1)); c.fillEllipse(in: CGRect(x: r.minX + 18 + CGFloat(i) * 20, y: r.minY + 20, width: 12, height: 12))
        }
        using(c) {
            words("resonance-and-ripples.pdf", 13, .bold, NSColor(white: 0.18, alpha: 1)).draw(at: CGPoint(x: r.minX + 92, y: r.minY + 10))
            words("Page \(scroll > 700 ? 2 : 1) of 2", 11, .regular, NSColor(white: 0.45, alpha: 1)).draw(at: CGPoint(x: r.minX + 92, y: r.minY + 27))
            var x = r.maxX - 28
            for name in ["magnifyingglass", "pencil.tip.crop.circle", "square.and.arrow.up", "plus.magnifyingglass", "minus.magnifyingglass"] { put(symbol(name, 14, NSColor(white: 0.32, alpha: 1)), centre: x, middle: r.minY + 26); x -= 36 }
        }
        c.restoreGState()
    }

    func picture(_ name: String) -> CGImage {
        if let hit = cache[name] { return hit }
        let raw = Pictures.cgImage(from: try! Data(contentsOf: demoDir.appending(path: "st/\(name).png")))!
        let c = Self.bitmap(raw.width, raw.height); c.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
        if cache.count > 8 { cache.removeAll() }
        cache[name] = c.makeImage()!; return cache[name]!
    }
    var spinners: [String: CGPoint] = [:]
    /// Where the progress wheel is in a captured panel: the middle of what differs from the strip behind it.
    func spinner(_ name: String) -> CGPoint {
        if let hit = spinners[name] { return hit }
        let part = picture(name).cropping(to: CGRect(x: 36, y: 66, width: 48, height: 70))!, c = Self.bitmap(48, 70)
        c.draw(part, in: CGRect(x: 0, y: 0, width: 48, height: 70))
        let d = c.data!.assumingMemoryBound(to: UInt8.self), base = Int(d[4 * (48 * 6 + 2)])
        var (x0, x1, y0, y1) = (99, 0, 99, 0)
        for y in 2..<68 { for x in 0..<48 where abs(Int(d[4 * (48 * y + x)]) - base) > 10 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        spinners[name] = CGPoint(x: (36 + Double(x0 + x1 + 1) / 2) / 2, y: (66 + Double(y0 + y1 + 1) / 2) / 2)
        return spinners[name]!
    }

    func resultPanel(_ c: CGContext, _ s: Shot, _ t: Double) {
        let shown = min(ease(t, s.start + 2.45, s.start + 2.6), 1 - ease(t, s.close, s.close + 0.2))
        guard shown > 0 else { return }
        let r = panel(s), (file, scroll) = state(s, t), name = "\(s.name)-\(file)", image = picture(name), w = image.width
        c.saveGState(); c.setAlpha(shown); c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -16), blur: 40, color: CGColor(gray: 0, alpha: 0.6)); c.addPath(rounded(r, 12)); c.setFillColor(CGColor(gray: 0.15, alpha: 1)); c.fillPath(); c.restoreGState()
        c.saveGState(); c.addPath(rounded(r, 12)); c.clip()
        let waiting = file.hasPrefix("w")
        let (head, foot): (CGFloat, CGFloat) = waiting ? (0, 0) : (89, 81)
        let middle = r.height - head - foot
        put(c, image.cropping(to: CGRect(x: 0, y: (head + scroll) * 2, width: CGFloat(w), height: middle * 2))!, CGRect(x: r.minX, y: r.minY + head, width: r.width, height: middle))
        if !waiting {
            put(c, image.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(w), height: head * 2))!, CGRect(x: r.minX, y: r.minY, width: r.width, height: head))
            put(c, image.cropping(to: CGRect(x: 0, y: CGFloat(image.height) - foot * 2, width: CGFloat(w), height: foot * 2))!, CGRect(x: r.minX, y: r.maxY - foot, width: r.width, height: foot))
        }
        if waiting || file.hasPrefix("r") {
            let at = spinner(name), box = CGRect(x: at.x - 10, y: at.y - 10, width: 20, height: 20)
            let wheel = image.cropping(to: CGRect(x: box.minX * 2, y: box.minY * 2, width: 40, height: 40))!
            c.saveGState(); c.translateBy(x: r.minX + at.x, y: r.minY + at.y); c.rotate(by: CGFloat(Int(t * 10) % 8) * .pi / 4)
            c.addEllipse(in: CGRect(x: -9.5, y: -9.5, width: 19, height: 19)); c.clip(); put(c, wheel, CGRect(x: -10, y: -10, width: 20, height: 20)); c.restoreGState()
        }
        c.restoreGState()
        c.addPath(rounded(r.insetBy(dx: 0.5, dy: 0.5), 12)); c.setStrokeColor(CGColor(gray: 1, alpha: 0.18)); c.setLineWidth(1); c.strokePath()
        c.endTransparencyLayer(); c.restoreGState()
    }

    /// The app's own overlay, given the same mouse events as in use.
    func selecting(_ c: CGContext, _ s: Shot, _ t: Double) {
        let u = t - s.start
        guard u > 0.95, u < 2.4 else { return }
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: 900 - p.y), modifierFlags: [], timestamp: 0, windowNumber: holder.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let at = pointer(t)
        overlay.mode = s.plot ? .plot : .check
        if u < 1.35 {
            // A press and release without a drag clears what an earlier frame selected.
            overlay.mouseDown(with: event(.leftMouseDown, at)); overlay.mouseDragged(with: event(.leftMouseDragged, at)); overlay.mouseUp(with: event(.leftMouseUp, at)); overlay.mouseMoved(with: event(.mouseMoved, at))
        } else { overlay.mouseDown(with: event(.leftMouseDown, selection(s.name).origin)); overlay.mouseDragged(with: event(.leftMouseDragged, at)) }
        c.saveGState(); c.beginTransparencyLayer(auxiliaryInfo: nil); c.translateBy(x: 0, y: 900); c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        overlay.draw(overlay.bounds)
        NSGraphicsContext.restoreGraphicsState(); c.endTransparencyLayer(); c.restoreGState()
    }

    func keys(_ c: CGContext, _ t: Double) {
        guard let s = Self.shots.first(where: { t > $0.start && t < $0.start + 1.6 }) else { return }
        let u = t - s.start, alpha = min(ease(u, 0, 0.2), 1 - ease(u, 1.25, 1.5)), down = u > 0.6 && u < 1.05
        c.saveGState(); c.setAlpha(alpha); c.beginTransparencyLayer(auxiliaryInfo: nil)
        for (i, key) in [("⌃", "control"), ("⌥", "option"), (s.plot ? "P" : "Q", "")].enumerated() {
            let r = CGRect(x: 960 - 189 + CGFloat(i) * 130, y: (s.name == "surface" ? 330 : 740) + (down ? 5 : 0), width: 118, height: 108)
            c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: down ? -2 : -8), blur: down ? 6 : 18, color: CGColor(gray: 0, alpha: 0.6)); c.addPath(rounded(r, 18)); c.setFillColor(CGColor(gray: down ? 0.26 : 0.14, alpha: 0.97)); c.fillPath(); c.restoreGState()
            c.addPath(rounded(r.insetBy(dx: 1, dy: 1), 17)); c.setStrokeColor(CGColor(gray: 1, alpha: down ? 0.6 : 0.25)); c.setLineWidth(2); c.strokePath()
            using(c) {
                write(words(key.0, 44, .medium, .white), centre: r.midX, middle: r.midY - (key.1.isEmpty ? 0 : 12))
                if !key.1.isEmpty { write(words(key.1, 17, .regular, NSColor(white: 1, alpha: 0.75)), centre: r.midX, middle: r.maxY - 22) }
            }
        }
        c.endTransparencyLayer(); c.restoreGState()
    }

    func card(_ c: CGContext, _ alpha: CGFloat, _ t: Double, end: Bool) {
        guard alpha > 0 else { return }
        c.saveGState(); c.setAlpha(alpha); c.beginTransparencyLayer(auxiliaryInfo: nil)
        put(c, blurred, CGRect(x: 0, y: 0, width: W, height: H)); c.setFillColor(CGColor(srgbRed: 0.03, green: 0.04, blue: 0.1, alpha: 0.5)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let u = end ? t - Self.endCard : t + 0.2
        using(c) {
            let lift = 26 * (1 - ease(u, 0.1, 1.0)), size: CGFloat = 250
            icon.draw(in: CGRect(x: 960 - size / 2, y: 235 + lift, width: size, height: size), from: .zero, operation: .sourceOver, fraction: ease(u, 0.1, 0.7), respectFlipped: true, hints: nil)
            write(words("Quod", 118, .bold, NSColor(white: 1, alpha: ease(u, 0.3, 0.9))), centre: 960, middle: 580 + lift)
            write(words(end ? "Open source, for macOS" : "Verify the math in any paper without leaving the page.", 42, .medium, NSColor(white: 1, alpha: 0.9 * ease(u, 0.6, 1.3))), centre: 960, middle: 698)
            if end {
                write(words("github.com/Kombuchameister/Quod", 34, .regular, NSColor(srgbRed: 0.62, green: 0.76, blue: 1, alpha: ease(u, 0.9, 1.6))), centre: 960, middle: 770)
            }
        }
        c.endTransparencyLayer(); c.restoreGState()
    }

    func frame(_ c: CGContext, _ t: Double) {
        c.saveGState(); c.translateBy(x: 0, y: CGFloat(H)); c.scaleBy(x: 1, y: -1); c.interpolationQuality = .high
        c.saveGState()
        let (x, y, z) = camera(t), k = 1.2 * z
        c.translateBy(x: 960, y: 540); c.scaleBy(x: k, y: k); c.translateBy(x: -x, y: -y)
        put(c, desktop, CGRect(origin: .zero, size: screen))
        paperWindow(c, t)
        for s in Self.shots { resultPanel(c, s, t) }
        for s in Self.shots { selecting(c, s, t) }
        let crossing = Self.shots.contains { t - $0.start > 0.95 && t - $0.start < 2.4 }
        let cursor = crossing ? NSCursor.crosshair : NSCursor.arrow, at = pointer(t), size = cursor.image.size
        let pressed = [(42.0, 43.45), (56.1, 56.25), (58.3, 58.45)].contains { t > $0.0 && t < $0.1 }
        using(c) {
            if pressed { c.setFillColor(CGColor(gray: 0.6, alpha: 0.4)); c.fillEllipse(in: CGRect(x: at.x - 13, y: at.y - 13, width: 26, height: 26)) }
            cursor.image.draw(in: CGRect(x: at.x - cursor.hotSpot.x, y: at.y - cursor.hotSpot.y, width: size.width, height: size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        c.restoreGState()
        keys(c, t)
        for (text, from, to) in captions {
            let a = min(ease(t, from, from + 0.35), 1 - ease(t, to, to + 0.3))
            guard a > 0 else { continue }
            using(c) {
                let s = words(text, 42, .semibold, .white), z = s.size(), box = CGRect(x: 960 - z.width / 2 - 38, y: 948 + 12 * (1 - ease(t, from, from + 0.35)), width: z.width + 76, height: 82)
                c.saveGState(); c.setAlpha(a); c.beginTransparencyLayer(auxiliaryInfo: nil)
                c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -6), blur: 24, color: CGColor(gray: 0, alpha: 0.5)); c.addPath(rounded(box, 41)); c.setFillColor(CGColor(srgbRed: 0.05, green: 0.07, blue: 0.15, alpha: 0.93)); c.fillPath(); c.restoreGState()
                c.addPath(rounded(box.insetBy(dx: 0.75, dy: 0.75), 40)); c.setStrokeColor(CGColor(gray: 1, alpha: 0.2)); c.setLineWidth(1.5); c.strokePath()
                write(s, centre: 960, middle: box.midY - 1)
                c.endTransparencyLayer(); c.restoreGState()
            }
        }
        card(c, 1 - ease(t, 2.5, 3.2), t, end: false)
        card(c, ease(t, Self.endCard, Self.endCard + 0.7), t, end: true)
        c.restoreGState()
    }

    /// Frames a..<b go to a film; with b < 0, one frame at a hundredths of a second goes to a picture.
    func run(_ a: Int, _ b: Int, _ out: String) throws {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        _ = holder
        let c = Self.bitmap(W, H)
        if b < 0 { frame(c, Double(a) / 100); try Pictures.png(c.makeImage()!)!.write(to: URL(fileURLWithPath: out)); return }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FFMPEG"]!)
        p.arguments = ["-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(W)x\(H)", "-r", "60", "-i", "-", "-c:v", "libx264", "-preset", "veryfast", "-crf", "12", "-pix_fmt", "yuv420p", "-threads", "2", out]
        p.standardInput = pipe; try p.run()
        for i in a..<min(b, Int(Self.total * fps)) { autoreleasepool { frame(c, Double(i) / fps); pipe.fileHandleForWriting.write(Data(bytesNoCopy: c.data!, count: W * H * 4, deallocator: .none)) } }
        try pipe.fileHandleForWriting.close(); p.waitUntilExit()
    }
}
