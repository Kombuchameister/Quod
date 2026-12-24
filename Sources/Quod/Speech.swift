import AppKit
import QuodCore

/// What VoiceOver is told, beyond the labels in the windows.
@MainActor
enum Speech {
    static var isOn: Bool { NSWorkspace.shared.isVoiceOverEnabled }

    /// Says something that happened without the user moving to it.
    static func announce(_ text: String, in window: NSWindow?) {
        guard isOn else { return }
        NSAccessibility.post(element: window ?? NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The verdict, and what was found where there is one step, or how the steps came out where there are several.
    nonisolated static func summary(of report: Report) -> String {
        guard let first = report.results.first else { return "\(report.overall.title). There is nothing to check." }
        guard report.results.count > 1 else { return "\(report.overall.title). \(MathRun.spoken(first.finding))" }
        let steps = report.results.map { "Step \($0.step.id): \($0.verdict.title)." }
        return "\(report.overall.title). " + steps.joined(separator: " ")
    }

    /// Names a formula in a control's label, as in "Edit omega greater than 0".
    nonisolated static func name(_ action: String, _ tex: String) -> String { "\(action) \(MathFormula.spoken(tex) ?? tex)" }
}
