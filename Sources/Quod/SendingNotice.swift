import AppKit
import QuodCore

/// Says what leaves the Mac, and to whom, before anything is sent to a provider for the first time.
@MainActor
enum SendingNotice {
    private static func key(_ provider: ModelProvider) -> String { "notice.sending.\(provider.rawValue)" }

    static func wasAccepted(_ provider: ModelProvider, in defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key(provider)) }

    /// Whether the selection may be sent. Asks once for each provider, and again the next time if the answer was no.
    static func accepted(for provider: ModelProvider = .current, in defaults: UserDefaults = .standard, ask: @MainActor (ModelProvider) -> Bool = show) -> Bool {
        if wasAccepted(provider, in: defaults) { return true }
        guard ask(provider) else { return false }
        defaults.set(true, forKey: key(provider))
        return true
    }

    /// The provider that the next request goes to, once the user has agreed to it. The request takes this one, whatever is set by the time it is made.
    static func agreed(in defaults: UserDefaults = .standard, ask: @MainActor (ModelProvider) -> Bool = show) -> ModelProvider? {
        let provider = ModelProvider.current
        return accepted(for: provider, in: defaults, ask: ask) ? provider : nil
    }

    static func message(for provider: ModelProvider) -> (title: String, text: String) {
        ("Send selections to \(provider.receiver)?",
         """
         For each check or plot, Quod sends your selection, the paper's text and pictures of relevant pages to \(provider.receiver). If it does not find the paper, it sends a picture of the window instead.

         Quod remembers definitions and assumptions from your earlier checks and plots of a paper, including those you confirmed, and sends them along with that paper. You can see and delete them under Paper Memory.

         Do not use it on unpublished or confidential documents that you may not share. The math itself runs on this Mac.
         """)
    }

    static func show(_ provider: ModelProvider) -> Bool {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = message(for: provider)
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
