// SPDX-License-Identifier: MIT
//
// ARM64 — an integer-arithmetic instruction optimizer for Apple-Silicon (AArch64/macOS) assembly.
//
// This is the "superoptimizer" example: you hand it a PROGRAM of ARM64 instructions; it recovers the dataflow
// they compute, packs every equivalent instruction sequence into the e-graph by equality saturation, and
// cost-based extraction pulls out the CHEAPEST one by a model of real instruction latencies. Assembly in,
// optimal assembly out. It showcases the two things that make ARM64 code generation interesting:
//   • strength reduction     — `mul x1, x0, #2`  becomes  `lsl x1, x0, #1`      (a multiply becomes a shift)
//   • instruction selection  — a mul + add fuse into one `madd`, and an add of a shifted value fuses into one
//     shifted-register `add x, y, z, lsl #k` — the e-graph selects these by rewriting a 2-node pattern into a
//     single fused node whose cost is one instruction, so extraction prefers it.
// Dead instructions vanish (only the result's dataflow is extracted) and common subexpressions are computed
// once (shared class + memoized emitter). Everything is VALUE-level; register allocation and scheduling (a real
// backend) are out of scope. Rewrites are 64-bit-wraparound-sound.
//
//   let arm = ARM64Optimizer()
//   arm.compile("""
//   mul x2, x0, #2
//   add x3, x2, x1
//   """)                         // "add x9, x1, x0, lsl #1"   — two instructions become one

@_exported import EGraphDSL

/// ARM64 integer operations, as value-producing nodes. `register`/`immediate` are inputs (already in a
/// register / encodable as an immediate); the rest are instructions with a latency (see `cost`).
@Language
public enum Instruction {
    @arity(0) case register(UInt32)   // an input value r0, r1, … (already in a register)
    @arity(0) case immediate(Int)     // a constant operand
    @arity(2) case add, subtract, multiply
    @arity(2) case bitwiseAnd, bitwiseOr, bitwiseExclusiveOr
    @arity(2) case logicalShiftLeft, logicalShiftRight
    @arity(1) case negate, bitwiseNot
    @arity(3) case multiplyAdd, multiplySubtract      // madd: a + b*c ;  msub: a − b*c
    // fused shifted-register forms — `<op> xd, xn, xm, lsl #k` (k is an `immediate` child):
    @arity(3) case addShiftedLeft, subShiftedLeft, andShiftedLeft, orrShiftedLeft, eorShiftedLeft
}

/// Constant folding, 64-bit wraparound-sound (so a folded value equals what the CPU would compute).
struct Folding: Analysis {
    typealias L = Instruction
    typealias Data = Int?
    func make(op: L.Op, children: [Data]) -> Data {
        switch op {
        case .immediate(let n): return n
        case .register:         return nil
        case .add:              return binary(children) { $0 &+ $1 }
        case .subtract:         return binary(children) { $0 &- $1 }
        case .multiply:         return binary(children) { $0 &* $1 }
        case .bitwiseAnd:       return binary(children) { $0 & $1 }
        case .bitwiseOr:        return binary(children) { $0 | $1 }
        case .bitwiseExclusiveOr: return binary(children) { $0 ^ $1 }
        case .logicalShiftLeft:  return binary(children) { $0 << $1 }
        case .logicalShiftRight: return binary(children) { $0 >> $1 }
        case .negate:  return children[0].map { 0 &- $0 }
        case .bitwiseNot: return children[0].map { ~$0 }
        // the fused forms are introduced by rewriting after folding, so they need no constant rule here
        case .multiplyAdd, .multiplySubtract, .addShiftedLeft, .subShiftedLeft,
             .andShiftedLeft, .orrShiftedLeft, .eorShiftedLeft: return nil
        }
    }
    mutating func join(_ into: inout Data, _ other: Data) -> DidChange {
        if into == nil, let o = other { into = o; return .changed }
        return .unchanged
    }
    private func binary(_ k: [Data], _ f: (Int, Int) -> Int) -> Data {
        guard let a = k[0], let b = k[1] else { return nil }
        return f(a, b)
    }
}

/// Approximate Apple-Silicon integer latencies (cycles). Inputs are free; a shifted-register add or a
/// multiply-add is still ONE instruction, so fusing two nodes into one is a real win; multiplies are dear.
func instructionLatency(_ op: Instruction) -> Int {
    switch op {
    case .register, .immediate: return 0
    case .add, .subtract, .bitwiseAnd, .bitwiseOr, .bitwiseExclusiveOr,
         .logicalShiftLeft, .logicalShiftRight, .negate, .bitwiseNot,
         .addShiftedLeft, .subShiftedLeft, .andShiftedLeft, .orrShiftedLeft, .eorShiftedLeft: return 1
    case .multiply, .multiplyAdd, .multiplySubtract: return 4
    }
}

public enum ARM64Error: Error, Equatable { case parse(String) }

// Readable typed pattern constructors for the rules.
private let a: Pattern<Instruction> = metavariable(0)
private let b: Pattern<Instruction> = metavariable(1)
private let c: Pattern<Instruction> = metavariable(2)
private let k: Pattern<Instruction> = metavariable(3)
private func imm(_ n: Int) -> Pattern<Instruction> { .op(.immediate(n), []) }
private typealias P = Pattern<Instruction>
private func add(_ l: P, _ r: P) -> P { .op(.add, [l, r]) }
private func sub(_ l: P, _ r: P) -> P { .op(.subtract, [l, r]) }
private func mul(_ l: P, _ r: P) -> P { .op(.multiply, [l, r]) }
private func and(_ l: P, _ r: P) -> P { .op(.bitwiseAnd, [l, r]) }
private func orr(_ l: P, _ r: P) -> P { .op(.bitwiseOr, [l, r]) }
private func eor(_ l: P, _ r: P) -> P { .op(.bitwiseExclusiveOr, [l, r]) }
private func lsl(_ l: P, _ r: P) -> P { .op(.logicalShiftLeft, [l, r]) }
private func lsr(_ l: P, _ r: P) -> P { .op(.logicalShiftRight, [l, r]) }
private func madd(_ x: P, _ y: P, _ z: P) -> P { .op(.multiplyAdd, [x, y, z]) }
private func msub(_ x: P, _ y: P, _ z: P) -> P { .op(.multiplySubtract, [x, y, z]) }
private func addShifted(_ x: P, _ y: P, _ s: P) -> P { .op(.addShiftedLeft, [x, y, s]) }
private func subShifted(_ x: P, _ y: P, _ s: P) -> P { .op(.subShiftedLeft, [x, y, s]) }
private func andShifted(_ x: P, _ y: P, _ s: P) -> P { .op(.andShiftedLeft, [x, y, s]) }
private func orrShifted(_ x: P, _ y: P, _ s: P) -> P { .op(.orrShiftedLeft, [x, y, s]) }
private func eorShifted(_ x: P, _ y: P, _ s: P) -> P { .op(.eorShiftedLeft, [x, y, s]) }

public struct ARM64Optimizer {
    let rules: RuleSet<Instruction>

    public init() {
        rules = RuleSet {
            // ── strength reduction: multiply by a constant → shifts/adds/subs ──────────────────────────────
            // powers of two → a single shift
            Rewrite("mul-2→lsl-1",  from: mul(a, imm(2)),  to: lsl(a, imm(1)))
            Rewrite("mul-4→lsl-2",  from: mul(a, imm(4)),  to: lsl(a, imm(2)))
            Rewrite("mul-8→lsl-3",  from: mul(a, imm(8)),  to: lsl(a, imm(3)))
            Rewrite("mul-16→lsl-4", from: mul(a, imm(16)), to: lsl(a, imm(4)))
            // 2^k+1 → x + (x<<k), which fuses into one shifted-register add
            Rewrite("mul-3→x+x<<1",  from: mul(a, imm(3)),  to: add(a, lsl(a, imm(1))))
            Rewrite("mul-5→x+x<<2",  from: mul(a, imm(5)),  to: add(a, lsl(a, imm(2))))
            Rewrite("mul-9→x+x<<3",  from: mul(a, imm(9)),  to: add(a, lsl(a, imm(3))))
            Rewrite("mul-17→x+x<<4", from: mul(a, imm(17)), to: add(a, lsl(a, imm(4))))
            // 2^k−1 → (x<<k) − x, a shift then a subtract
            Rewrite("mul-7→x<<3-x",  from: mul(a, imm(7)),  to: sub(lsl(a, imm(3)), a))
            Rewrite("mul-15→x<<4-x", from: mul(a, imm(15)), to: sub(lsl(a, imm(4)), a))
            // small composites → sum of two shifts
            Rewrite("mul-6→x<<1+x<<2",  from: mul(a, imm(6)),  to: add(lsl(a, imm(1)), lsl(a, imm(2))))
            Rewrite("mul-10→x<<1+x<<3", from: mul(a, imm(10)), to: add(lsl(a, imm(1)), lsl(a, imm(3))))
            Rewrite("mul-12→x<<2+x<<3", from: mul(a, imm(12)), to: add(lsl(a, imm(2)), lsl(a, imm(3))))

            // ── algebraic identities ──────────────────────────────────────────────────────────────────────
            Rewrite("add-0", from: add(a, imm(0)), to: a)
            Rewrite("sub-0", from: sub(a, imm(0)), to: a)
            Rewrite("mul-1", from: mul(a, imm(1)), to: a)
            Rewrite("mul-0", from: mul(a, imm(0)), to: imm(0))
            Rewrite("sub-self", from: sub(a, a), to: imm(0))
            Rewrite("and-self", from: and(a, a), to: a)
            Rewrite("orr-self", from: orr(a, a), to: a)
            Rewrite("eor-self", from: eor(a, a), to: imm(0))
            Rewrite("and-0", from: and(a, imm(0)), to: imm(0))
            Rewrite("orr-0", from: orr(a, imm(0)), to: a)
            Rewrite("eor-0", from: eor(a, imm(0)), to: a)
            Rewrite("and-allones", from: and(a, imm(-1)), to: a)
            Rewrite("lsl-0", from: lsl(a, imm(0)), to: a)
            Rewrite("lsr-0", from: lsr(a, imm(0)), to: a)
            Rewrite("neg-neg", from: .op(.negate, [.op(.negate, [a])]), to: a)
            Rewrite("not-not", from: .op(.bitwiseNot, [.op(.bitwiseNot, [a])]), to: a)

            // ── instruction selection: fuse two nodes into one real ARM64 instruction ──────────────────────
            Rewrite("fuse-madd",      from: add(a, mul(b, c)), to: madd(a, b, c))
            Rewrite("fuse-madd-comm", from: add(mul(b, c), a), to: madd(a, b, c))
            Rewrite("fuse-msub",      from: sub(a, mul(b, c)), to: msub(a, b, c))
            Rewrite("fuse-add-shift",      from: add(a, lsl(b, k)), to: addShifted(a, b, k))
            Rewrite("fuse-add-shift-comm", from: add(lsl(b, k), a), to: addShifted(a, b, k))
            Rewrite("fuse-sub-shift",      from: sub(a, lsl(b, k)), to: subShifted(a, b, k))
            Rewrite("fuse-and-shift",      from: and(a, lsl(b, k)), to: andShifted(a, b, k))
            Rewrite("fuse-and-shift-comm", from: and(lsl(b, k), a), to: andShifted(a, b, k))
            Rewrite("fuse-orr-shift",      from: orr(a, lsl(b, k)), to: orrShifted(a, b, k))
            Rewrite("fuse-orr-shift-comm", from: orr(lsl(b, k), a), to: orrShifted(a, b, k))
            Rewrite("fuse-eor-shift",      from: eor(a, lsl(b, k)), to: eorShifted(a, b, k))
            Rewrite("fuse-eor-shift-comm", from: eor(lsl(b, k), a), to: eorShifted(a, b, k))
        }
    }

    /// Optimize an ARM64 program: parse the instructions into their dataflow, saturate, and print the cheapest
    /// instruction sequence computing the same result.
    public func compile(_ source: String) throws -> String {
        var g = EGraph<Instruction, Folding, NoSlots>(analysis: Folding())
        g.enableAnalysisPropagation()
        let root = try g.lowerProgram(Array(source))
        for _ in 0..<30 { let stop = g.saturate(rules); let grew = g.reifyConstants(); if stop == .saturated && !grew { break } }
        return g.emit(root)
    }
}
