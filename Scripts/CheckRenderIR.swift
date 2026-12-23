// SPDX-License-Identifier: MIT
// Inspect optimized, whole-module LLVM IR so the check includes compiler-
// generated calls, e.g. Swift object allocation, reference counts and once
// tokens. Reject unrecognized callees and indirect calls in the live paths.
import Foundation

private let roots = [
    "__neiro_audio_source_block_invoke", "__neiro_midi_input_block_invoke",
    "neiro_midi_receive", "neiro_midi_receive_translating", "nk_limit_planar", "nk_midi_words", "nk_midi2_words",
    "neiro_live_send", "neiro_live_send_channels", "neiro_live_send_sysex", "neiro_live_retain", "neiro_live_panic",
    "neiro_live_set_input_refresh", "neiro_live_input_refresh",
    "neiro_live_render", "neiro_live_render_planar", "neiro_live_last_frames", "neiro_live_overruns",
    "neiro_synth_write", "neiro_synth_write_port", "neiro_synth_send", "neiro_synth_send_port",
    "neiro_synth_send_channel", "neiro_synth_select", "neiro_synth_selection", "neiro_synth_note_target", "neiro_synth_set_gain", "neiro_synth_active_voices",
    "neiro_synth_render", "neiro_synth_render_planar", "neiro_synth_mix_f32", "neiro_synth_mix_i32",
    "neiro_synth_mix_planar", "neiro_synth_advance", "neiro_synth_reset", "neiro_synth_release_notes",
]

private let allowed: Set<String> = [
    "memset", "memmove", "memcpy", "bzero",
    "copysignf", "cosf", "sinf", "log10f", "fmod", "sqrt", "floor", "round",
    "exp2", "exp2f", "log2", "cos", "sin", "__exp10", "__exp10f",
    // The fractional loop prefix uses Double.rounded(.up). This lowers
    // to frintp on arm64, roundsd on macOS x86 and ceil in the Intel simulator.
    "llvm.ceil.f64",
    // The negative half of the WX lip curve can lower to saturating
    // subtraction (adds + csel on arm64). Allow just this integer width.
    "llvm.usub.sat.i64",
    // simd_min caps the two Float envelopes independently. This is
    // one FMINNM .2S instruction in the Apple Silicon vibrato loop.
    "llvm.aarch64.neon.fminnm.v2f32",
    "llvm.trap", "llvm.experimental.noalias.scope.decl", "llvm.assume",
]

private let intrinsics = [
    "lifetime.start", "lifetime.end", "memcpy", "memmove", "memset",
    "cttz", "ctlz", "ctpop", "bitreverse", "bswap", "fshl", "fshr",
    "sadd.with.overflow", "ssub.with.overflow", "smul.with.overflow",
    "uadd.with.overflow", "usub.with.overflow", "umul.with.overflow",
    "smax", "smin", "umax", "umin", "minnum", "maxnum", "fabs", "fma",
    "copysign", "cos", "sin", "exp10", "exp2", "log2", "log10", "sqrt", "floor", "round",
    "vector.reduce.add", "vector.reduce.fadd", "vector.reduce.or", "vector.reduce.and",
].map { "llvm.\($0)." }

private struct Graph {
    private let calls: [String: Set<String>]

    // Match the callee, not globals passed as operands. A '%' designates
    // a function pointer. Aliases and other unknown syntax fail closed.
    init(_ ir: String) {
        let instruction = try! NSRegularExpression(pattern:
            #"^\s*(?:%(?:"[^"]+"|[-\w.$]+)\s*=\s*)?(?:(?:tail|musttail|notail)\s+)?(?:call|invoke|callbr)\b"#)
        let symbol = try! NSRegularExpression(pattern: #"[%@](?:"[^"]+"|[-\w.$]+)(?=\s*\()"#)
        // Swift 6.3 emits empty assembly with a constant operand to keep
        // trap sites distinct. It has no instructions or callable target.
        let marker = try! NSRegularExpression(pattern:
            #"^\s*(?:tail )?call void asm sideeffect "", "n"\(i32 [0-9]+\)(?: #[0-9]+)?(?:, ![\w.]+ ![0-9]+)*$"#)
        var calls = [String: Set<String>]()
        var current: String?
        ir.enumerateLines { line, _ in
            if line == "}" { current = nil; return }
            let definition = line.hasPrefix("define ")
            if !definition && current == nil { return }
            let range = NSRange(line.startIndex..., in: line)
            if !definition && instruction.firstMatch(in: line, range: range) == nil { return }
            if line.contains(" asm ") && marker.firstMatch(in: line, range: range) != nil { return }
            guard let match = symbol.firstMatch(in: line, range: range),
                  let nameRange = Range(match.range, in: line),
                  line[nameRange].first == "@", !line.contains(" asm ") else {
                precondition(!definition, "Could not read definition \(line)")
                calls[current!]!.insert("indirect or unknown call \(line.prefix(120))")
                return
            }
            let name = line[nameRange].dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if definition {
                current = name
                calls[name] = []
            } else {
                calls[current!]!.insert(name)
            }
        }
        self.calls = calls
    }

    func check(_ entries: [String]) -> (count: Int, failures: [String]) {
        var seen = Set<String>(), errors = [String]()
        var queue = entries.map { [$0] }
        while let path = queue.popLast() {
            let name = path.last!
            guard seen.insert(name).inserted else { continue }
            if let children = calls[name] {
                for child in children.sorted() { queue.append(path + [child]) }
            } else if !allowed.contains(name) && !intrinsics.contains(where: name.hasPrefix) {
                errors.append(path.joined(separator: " -> "))
            }
        }
        return (seen.count, errors)
    }
}

private func selfTest() {
    func failures(_ body: String, _ root: String = "entry") -> Int {
        Graph("""
        define void @entry() {
          tail call swiftcc void @"$sNested"()
        }
        define swiftcc void @"$sNested"() {
          \(body)
        }
        """).check([root]).failures.count
    }
    precondition(failures("call void @llvm.memset.p0.i64()") == 0)
    precondition(failures("%0 = call i64 @llvm.vector.reduce.add.v16i64(<16 x i64> %vec)") == 0)
    precondition(failures("%0 = call double @llvm.ceil.f64(double %value)") == 0)
    precondition(failures("%0 = call double @llvm.ceil.unknown(double %value)") == 1)
    precondition(failures("%0 = call i64 @llvm.usub.sat.i64(i64 %x, i64 -8192)") == 0)
    precondition(failures("%0 = call i64 @llvm.usub.sat.unknown(i64 %x, i64 -8192)") == 1)
    let vmin = "%0 = call <2 x float> @llvm.aarch64.neon.fminnm.v2f32(<2 x float> %x, <2 x float> %y)"
    precondition(failures(vmin) == 0)
    precondition(failures(vmin.replacingOccurrences(of: "v2f32", with: "v4f32")) == 1)
    precondition(failures(vmin.replacingOccurrences(of: "fminnm", with: "unknown")) == 1)
    precondition(failures("call void @entry()") == 0)
    precondition(failures(#"tail call void asm sideeffect "", "n"(i32 6) #18, !noalias !60"#) == 0)
    precondition(failures("call void @entry()", "missing") == 1)
    for body in ["%0 = call ptr @malloc(i64 16)", "call void @swift_release(ptr %object)",
                 "call void @swift_once(ptr %tok, ptr @init)", "call void @pthread_mutex_lock()",
                 "%0 = invoke i32 %fn() to label %ok unwind label %fail",
                 "callbr void asm sideeffect \"\", \"\"() to label %ok []",
                 #"call void asm sideeffect "bl _malloc", "n"(i32 2)"#,
                 #"call void asm sideeffect "", "r"(i32 %value)"#,
                 "call void @llvm.vector.reduce.unknown.v16i64()", "call void @llvm.unknown()"] {
        precondition(failures(body) == 1, "Expected to reject \(body)")
    }
}

selfTest()
precondition(CommandLine.arguments.count > 1)
for file in CommandLine.arguments.dropFirst() {
    let graph = Graph(try String(contentsOfFile: file, encoding: .utf8))
    let result = graph.check(roots)
    if !result.failures.isEmpty {
        for message in result.failures { print("\(file) \(message)") }
        exit(1)
    }
    print("Verified \(roots.count) realtime entry points and \(result.count) reachable symbols in \((file as NSString).lastPathComponent)")
}
