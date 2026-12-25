import CoreGraphics
import XCTest
@testable import QuodCore

/// macOS may never deliver a picture, and does not stop trying when it is told to.
final class CaptureTests: XCTestCase {
    private struct Failure: Error {}
    private let picture = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!

    /// Longer than any test waits, and deaf to being cancelled.
    @Sendable private static func never() async -> CGImage? {
        await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + 20) { done.resume(returning: nil) } }
    }

    private func seconds(_ work: () async throws -> Void) async rethrows -> Double {
        let start = Date()
        try await work()
        return Date().timeIntervalSince(start)
    }

    func testASelectionThatNeverComesEndsWithAMessage() async throws {
        let picture = picture
        let took = await seconds {
            do {
                _ = try await Capture.pictures(within: 0.3, selection: { _ = await Self.never(); return picture }, window: { picture })
                XCTFail("It did not wait for the picture and had none")
            } catch { XCTAssertEqual(error.localizedDescription, Capture.late) }
        }
        XCTAssertLessThan(took, 5)
    }

    func testTheSelectionIsEnoughWhereTheWindowFails() async throws {
        let picture = picture
        let took = try await seconds {
            let late = try await Capture.pictures(within: 0.3, selection: { picture }, window: { await Self.never() })
            XCTAssertNil(late.window)
            let failed = try await Capture.pictures(selection: { picture }, window: { throw Failure() })
            XCTAssertNil(failed.window)
        }
        XCTAssertLessThan(took, 5)
        let both = try await Capture.pictures(selection: { picture }, window: { picture })
        XCTAssertNotNil(both.window)
    }

    func testAnErrorIsPassedOnAndStoppingEndsTheWait() async throws {
        do { _ = try await Capture.waiting(10, "late") { throw Failure() }; XCTFail("No error") } catch { XCTAssertTrue(error is Failure) }
        let check = Task { try await Capture.waiting(15, "late") { await Self.never() } }
        let took = await seconds {
            try? await Task.sleep(for: .milliseconds(100))
            check.cancel()
            do { _ = try await check.value; XCTFail("It was not stopped") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        }
        XCTAssertLessThan(took, 5)
    }
}
