import Foundation
import Darwin

@main
struct TestRunner {
    static func main() async {
        let results = await TestCases.runAll()
        var failed = 0
        for result in results {
            if result.failures.isEmpty {
                print("PASS  \(result.name)")
            } else {
                failed += 1
                print("FAIL  \(result.name)")
                for failure in result.failures {
                    print("      - \(failure)")
                }
            }
        }
        print("—")
        if failed == 0 {
            print("OK: všech \(results.count) testů prošlo.")
        } else {
            print("CHYBA: \(failed) z \(results.count) testů selhalo.")
            exit(1)
        }
    }
}
