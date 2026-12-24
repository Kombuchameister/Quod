import AppKit
import SwiftUI
import XCTest
@testable import Quod
@testable import QuodCore

@MainActor
final class WindowTests: XCTestCase {
    func testResultStandsBesideTheSelection() {
        let (screen, size) = (CGRect(x: 0, y: 0, width: 1500, height: 900), CGSize(width: 460, height: 620))
        for spot in [CGRect(x: 100, y: 500, width: 400, height: 60), CGRect(x: 950, y: 100, width: 400, height: 60)] {
            let shown = CGRect(origin: ResultPanel.origin(size: size, beside: spot, in: screen), size: size)
            XCTAssertTrue(screen.contains(shown) && !shown.intersects(spot))
        }
        let wide = CGRect(origin: ResultPanel.origin(size: size, beside: CGRect(x: 100, y: 400, width: 1300, height: 90), in: screen), size: size)
        XCTAssertTrue(screen.contains(wide))
    }

    func testDraggingSelectsAndEscapeCancels() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: true)
        let view = SelectionView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = view
        var results: [CGRect?] = []
        view.done = { results.append($0) }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try mouse(.leftMouseDown, 200, 200))
        view.mouseUp(with: try mouse(.leftMouseUp, 200, 200))
        XCTAssertTrue(results.isEmpty, "A click selects nothing")
        view.mouseDown(with: try mouse(.leftMouseDown, 200, 200))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 50, 120))
        view.mouseUp(with: try mouse(.leftMouseUp, 50, 120))
        view.cancelOperation(nil)
        XCTAssertEqual(results, [CGRect(x: 50, y: 120, width: 150, height: 80), nil])
    }

    func testPanelKeepsTheDraggedSizeWithinTheScreen() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "quod-window-tests"))
        defer { defaults.removePersistentDomain(forName: "quod-window-tests") }
        let screen = CGSize(width: 1500, height: 900)
        XCTAssertEqual(ResultPanel.Kind.check.size(on: screen, in: defaults), CGSize(width: 500, height: 760))
        ResultPanel.Kind.check.remember(CGSize(width: 640, height: 500), in: defaults)
        XCTAssertEqual(ResultPanel.Kind.check.size(on: screen, in: defaults), CGSize(width: 640, height: 500))
        XCTAssertEqual(ResultPanel.Kind.plot.size(on: screen, in: defaults), CGSize(width: 540, height: 760), "Each kind keeps its own")
        XCTAssertEqual(ResultPanel.Kind.check.size(on: CGSize(width: 600, height: 400), in: defaults), CGSize(width: 560, height: 360))
    }

    func testEdgesAndCornersThatCanBeDragged() {
        let size = CGSize(width: 500, height: 700)
        let edges: [(CGFloat, CGFloat, EdgeCursors.Edge?)] = [
            (250, 350, nil), (1, 350, .left), (499, 350, .right), (250, 1, .bottom), (250, 699, .top),
            (2, 2, .bottomLeft), (498, 9, .bottomRight), (9, 698, .topLeft), (498, 698, .topRight), (600, 350, nil),
        ]
        for (x, y, edge) in edges { XCTAssertEqual(EdgeCursors.edge(at: CGPoint(x: x, y: y), in: size), edge, "\(x), \(y)") }
    }

    /// Set QUOD_SNAPSHOTS to a folder to get pictures of the result window.
    func testResultWindowDraws() throws {
        let model = CheckModel()
        let steps = [
            PlannedStep(id: 1, operation: "conjugate the response", left: #"Abs[\[Chi][\[Omega]]]^2"#, right: #"1/(m^2 ((Subscript[\[Omega], 0]^2 - \[Omega]^2)^2 + \[Gamma]^2 \[Omega]^2))"#),
            PlannedStep(id: 2, left: #"Im[\[Chi][\[Omega]]]"#, right: #"-\[Gamma] \[Omega]/(m ((Subscript[\[Omega], 0]^2 - \[Omega]^2)^2 + \[Gamma]^2 \[Omega]^2))"#),
        ]
        let context = [
            ContextItem(id: "chi", kind: .definition, latex: #"\chi(\omega)=\frac{1}{m}\frac{1}{\omega_0^2-\omega^2-i\gamma\omega}"#, symbol: #"\[Chi]"#, parameters: [#"\[Omega]"#],
                        wolfram: #"1/(m (Subscript[\[Omega], 0]^2 - \[Omega]^2 - I \[Gamma] \[Omega]))"#, quote: "The linear response function of the damped oscillator is", grounding: .paper(page: 1)),
            ContextItem(id: "m", kind: .domain, latex: "m>0", wolfram: "m > 0", quote: "a particle of mass m>0", grounding: .paper(page: 1)),
            ContextItem(id: "w", kind: .domain, latex: #"\omega_0>0"#, wolfram: #"Subscript[\[Omega], 0] > 0"#, grounding: .notFound),
        ]
        let tex = #"\frac{\gamma\omega}{\left(\omega_0^2-\omega^2\right)^2+\gamma^2\omega^2}"#
        let results = [
            StepResult(step: steps[0], verdict: .conditional, finding: #"Proved symbolically. It relies on $\omega_0>0$, which Quod did not find in the paper."#, readLeft: #"|\chi(\omega)|^2"#, readRight: #"\frac{1}{m^2\left(\left(\omega_0^2-\omega^2\right)^2+\gamma^2\omega^2\right)}"#),
            StepResult(step: steps[1], verdict: .wrong, finding: "The two sides differ. At m = 1.2, γ = 0.4: left side = 0.31, right side = -0.31.", readLeft: #"\text{Im}(\chi(\omega))"#, readRight: "-" + tex),
        ]
        model.report = Report(plan: Plan(latex: [#"\operatorname{Im}\chi(\omega)=-\frac{1}{m}"# + tex], context: context, steps: steps, missing: [], model: "claude-opus-5-6"),
                              results: results, script: "", paperTitle: "response.pdf", page: 3, limits: [], kernel: "Mathematica 13.2.1", seconds: 14)
        model.phase = .done
        for dark in [false, true] {
            let view = NSHostingView(rootView: ResultView(model: model).frame(width: 460, height: 1150).background(Color(nsColor: .windowBackgroundColor)))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame = CGRect(x: 0, y: 0, width: 460, height: 1150)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            if let folder = ProcessInfo.processInfo.environment["QUOD_SNAPSHOTS"] {
                try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/result-\(dark ? "dark" : "light").png"))
            }
        }
        XCTAssertNotNil(MathFormula(results[0].readRight, size: 15, display: true, textFont: CTFontCreateUIFontForLanguage(.system, 15, nil)!))
    }
}

final class ShortcutTests: XCTestCase {
    func testAnyShortcutThatDoesNotGetInTheWayOfTyping() {
        let made = Shortcut.recorded(key: 46, modifiers: [.command, .shift, .function], character: "M")
        XCTAssertEqual(made?.title, "⇧⌘M")
        XCTAssertEqual(made?.character, "m")
        XCTAssertEqual(made.flatMap { Shortcut(stored: $0.stored) }, made)
        XCTAssertNil(Shortcut.recorded(key: 46, modifiers: [.shift], character: "m"))
        XCTAssertEqual(Shortcut.recorded(key: 96, modifiers: [], character: "\u{F708}")?.title, "F5")
        XCTAssertEqual(Shortcut.recorded(key: 49, modifiers: [.option], character: " ")?.title, "⌥Space")
        XCTAssertNil(Shortcut(stored: "controlOptionQ"), "What an earlier build saved gives way to the standard one")
        XCTAssertEqual(Shortcut.standard.title, "⌃⌥Q")
    }

    /// The demo's own case: the message names the force as the paper does, and the window can set that name as maths.
    func testAFailingStepNamesSubscriptedSymbolsAsMaths() async throws {
        let result = try await StepTable(given: ["m > 0", #"\[Gamma] > 0"#, #"Subscript[\[Omega], 0] > 0"#, "Subscript[F, 0] > 0"], steps: [
            (#"Subscript[F, 0]^2 Subscript[\[Omega], 0]/(2 m \[Gamma])"#, #"Subscript[F, 0]^2 Subscript[\[Omega], 0]/(m \[Gamma])"#, [.wrong])]).check(sympy: false)[0]
        XCTAssertTrue(result.finding.contains("$F_{0}$ = "), result.finding)
        XCTAssertFalse(result.finding.contains("Subscript["), result.finding)
        for run in MathRun.find(in: result.finding as NSString) {
            XCTAssertNotNil(MathFormula(run.source, size: 13.5, display: false, textFont: CTFontCreateUIFontForLanguage(.system, 13.5, nil)!), run.source)
        }
    }
}
