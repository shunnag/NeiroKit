import Foundation
import NeiroKit

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "inspect" {
    let bank = try SoundFont(url: URL(fileURLWithPath: CommandLine.arguments[2]))
    print("\(bank.name)  \(bank.bitDepth)-bit  \(bank.presets.count) presets")
    for p in bank.presets { print("\(p.bank)\t\(p.program)\t\(p.name)") }
}
