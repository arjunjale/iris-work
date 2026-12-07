import Foundation
@testable import Iris

func tempFile(bytes: Int, seed: UInt8 = 7) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("iris-test-\(UUID().uuidString).bin")
    try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
    return url
}
