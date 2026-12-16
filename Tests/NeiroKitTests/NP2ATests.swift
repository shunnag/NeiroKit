// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Testing

@Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_NP2_ROOT"] != nil))
func np2aHostContract() throws {
    let path = try #require(ProcessInfo.processInfo.environment["NEIRO_NP2_ROOT"])
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    try Fixture.withFile(Fixture.sf2()) { bank in
        let process = Process()
        process.executableURL = root.appendingPathComponent("Examples/NP2A/check.sh")
        process.arguments = [path, bank.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
#endif
