import CoreGraphics
import QuodCore

/// What a check or a plot reaches for outside its window: the user's yes, the screen, the paper and the model. Tests put their own in place.
struct Outside: Sendable {
    /// Whom the user agreed to send to, or nil. Asks if they have not said so yet.
    var agreed: @MainActor @Sendable () -> ModelProvider? = { SendingNotice.agreed() }
    var images: @Sendable (CGRect, WindowInfo?) async throws -> (selection: CGImage, window: CGImage?) = { try await Capture.images(of: $0, window: $1) }
    var paper: @Sendable (PaperFinder, WindowInfo?) async -> PaperFinder.Found = { await $0.paper(in: $1) }
    var engine: @Sendable (_ provider: ModelProvider, _ effort: String, GlossaryStore?) -> Engine = { Engine(provider: $0, effort: $1, glossary: $2) }
}
