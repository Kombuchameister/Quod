import XCTest
@testable import QuodCore

/// A kernel to test with. Where there is none, as on GitHub, the test is left out.
func wolframKernel() throws -> String {
    guard let kernel = WolframRunner.kernels.first else { throw XCTSkip("No Wolfram kernel") }
    return kernel
}
