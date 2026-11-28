// Run: eval "$(scripts/xcode_env.sh)"; xcrun swiftc -O VintageSnap/Engine/RawMerge.swift tests/raw_merge_test.swift -o /tmp/mt
//      /tmp/mt <a test-roll .raw16> <a scratch folder>
// 2026-11-28 (soft weights): shifts found exactly, 98% of tiles agree, moved patch error 0.23, noise x0.55, 1.1 s.
// 2026-11-21 on R001_F01: shifts (6,-4) (-10,8) (2,2) found exactly, 98% of tiles kept, the moved
// patch rejected (error 0.84), noise x0.58 of one frame, 0.44 s.

import Foundation
// A test of RawMerge on a real negative: three extra frames made from it, each shifted by a known
// even amount with fresh noise, and one with a patch "moved"; the merge must find the shifts,
// reject the moved patch, and lower the noise.
let src = URL(fileURLWithPath: CommandLine.arguments[1])
let dir = URL(fileURLWithPath: CommandLine.arguments[2])
let w = 4096, h = 3072
let neg = dir.appendingPathComponent("t.raw16")
try? FileManager.default.removeItem(at: neg)
try FileManager.default.copyItem(at: src, to: neg)
try FileManager.default.copyItem(at: src.deletingPathExtension().appendingPathExtension("rawmeta.json"), to: dir.appendingPathComponent("t.rawmeta.json"))
let base: [UInt16] = try Data(contentsOf: src).withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
var rng = SystemRandomNumberGenerator()
func gauss() -> Double { let u = Double.random(in: 1e-9..<1, using: &rng), v = Double.random(in: 0..<1, using: &rng); return (-2 * log(u)).squareRoot() * cos(2 * .pi * v) }
func noisy(_ a: [UInt16]) -> [UInt16] { a.map { v in UInt16(min(max(Double(v) + gauss() * max(Double(v) - 64, 1).squareRoot() * 0.7, 0), 1023)) } }
// the reference itself gets noise too (a fresh capture)
let refNoisy = noisy(base)
try refNoisy.withUnsafeBytes { try Data($0).write(to: neg) }
let want = [(6, -4), (-10, 8), (2, 2)]
var extras: [[UInt16]] = []
for (k, s) in want.enumerated() {
    var e = [UInt16](repeating: 64, count: w * h)
    for y in 0..<h { for x in 0..<w {
        let sx = x - s.0, sy = y - s.1                 // ex[x + ox] = ref[x]: content moved by +s
        if sx >= 0 && sy >= 0 && sx < w && sy < h { e[y * w + x] = base[sy * w + sx] }
    } }
    if k == 1 { for y in 1000..<1200 { for x in 2000..<2300 { e[y * w + x] = 1000 } } }   // something moved
    extras.append(noisy(e))
}
let r = try RawMerge.merge(raw16: neg, extras: extras, w: w, h: h)
print("want shifts", want, "got", r.shifts.map { "(\($0.0), \($0.1))" }, "kept", r.kept.map { String(format: "%.3f", $0) })
// noise: in a flat dark-ish region, std of (merged/N - base) vs (refNoisy - base)
let merged: [UInt16] = try Data(contentsOf: neg).withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
let meta = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("t.rawmeta.json"))) as! [String: Any]
let n = Double(r.frames)
func std(_ f: (Int) -> Double) -> Double { var s = 0.0, s2 = 0.0, c = 0.0; for y in stride(from: 400, to: 2600, by: 3) { for x in stride(from: 400, to: 3600, by: 3) { let v = f(y * w + x); s += v; s2 += v * v; c += 1 } }; return (s2 / c - (s / c) * (s / c)).squareRoot() }
let single = std { Double(refNoisy[$0]) - Double(base[$0]) }
let mergedErr = std { (meta["white"] as! Double) > 2000 ? Double(merged[$0]) / n - Double(base[$0]) : Double(merged[$0]) - Double(base[$0]) }
print(String(format: "noise vs truth: single %.2f, merged %.2f (x%.2f)", single, mergedErr, mergedErr / single), "white", meta["white"]!, "frames", meta["mergedFrames"]!)
// the moved patch: merged there should equal ~N x ref, not include 1000s
let patch = (1000..<1200).flatMap { y in (2000..<2300).map { x in Double(merged[y * w + x]) / n - Double(base[y * w + x]) } }
print(String(format: "moved patch mean error %.2f (should be near 0, not hundreds)", patch.reduce(0, +) / Double(patch.count)))
