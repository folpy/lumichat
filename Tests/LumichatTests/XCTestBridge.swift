import XCTest

/// Most pro `swift test` v Xcode: spouští stejné sdílené testy jako lokální runner (run_tests.sh).
final class LumichatTests: XCTestCase {
    func testAll() async throws {
        let results = await TestCases.runAll()
        for result in results {
            XCTAssertTrue(
                result.failures.isEmpty,
                "\(result.name): \(result.failures.joined(separator: "; "))"
            )
        }
    }
}
