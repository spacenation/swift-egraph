// SPDX-License-Identifier: MIT
//
// The ARM64 example's front end (an assembly PROGRAM → dataflow e-graph) and back end (cheapest expression →
// assembly text). You hand it a sequence of instructions; it hands back the optimal sequence.

import EGraphDSL

// MARK: - front end: parse an ARM64 program into the dataflow it computes

extension EGraph where L == Instruction, A == Folding, S == NoSlots {

    /// Parse a sequence of ARM64 instructions (one per line) into the dataflow they compute, returning the class
    /// of the LAST instruction's destination — the program's result. A register read before it is written is a
    /// program input (`register(n)`); instructions that don't reach the result are dead and simply never appear
    /// in the output. Supported forms (`<op>` is a register `xN` or an immediate `#k`):
    ///   mov  xD, <op>                                   neg/mvn xD, xN
    ///   add|sub|mul|and|orr|eor|lsl|lsr xD, xN, <op>[, lsl #k]
    ///   madd xD, xN, xM, xA      (xN*xM + xA)
    mutating func lowerProgram(_ source: [Character]) throws -> ClassID {
        var current: [UInt32: ClassID] = [:]      // register → the value it currently holds
        var inputs: [UInt32: ClassID] = [:]       // cached input register(n) nodes
        var result: ClassID?

        for rawLine in String(source).split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = trim(rawLine)
            if line.isEmpty { continue }
            guard let space = line.firstIndex(of: " ") else { throw ARM64Error.parse("expected operands: '\(line)'") }
            let mnemonic = String(line[..<space])
            let fields = line[line.index(after: space)...].split(separator: ",").map { trim($0) }
            guard let first = fields.first else { throw ARM64Error.parse("no destination: '\(line)'") }
            let dest = try registerNumber(first)
            let rhs: ClassID
            switch mnemonic {
            case "mov":
                guard fields.count == 2 else { throw ARM64Error.parse("mov takes 2 operands") }
                rhs = try resolveOperand(fields[1], &current, &inputs)
            case "neg", "mvn":
                guard fields.count == 2 else { throw ARM64Error.parse("\(mnemonic) takes 2 operands") }
                rhs = add(op: mnemonic == "neg" ? .negate : .bitwiseNot,
                          children: [resolveRegister(try registerNumber(fields[1]), &current, &inputs)])
            case "madd", "msub":                      // madd/msub xD, xN, xM, xA  =  xA ± xN*xM
                guard fields.count == 4 else { throw ARM64Error.parse("\(mnemonic) takes 4 operands") }
                let n = resolveRegister(try registerNumber(fields[1]), &current, &inputs)
                let m = resolveRegister(try registerNumber(fields[2]), &current, &inputs)
                let acc = resolveRegister(try registerNumber(fields[3]), &current, &inputs)
                rhs = add(op: mnemonic == "madd" ? .multiplyAdd : .multiplySubtract, children: [acc, n, m])
            case "add", "sub", "mul", "and", "orr", "eor", "lsl", "lsr":
                guard fields.count == 3 || fields.count == 4 else { throw ARM64Error.parse("\(mnemonic) takes 3–4 operands") }
                let s1 = resolveRegister(try registerNumber(fields[1]), &current, &inputs)
                var s2 = try resolveOperand(fields[2], &current, &inputs)
                if fields.count == 4 { s2 = try applyShift(fields[3], s2) }
                rhs = add(op: try binaryOperation(mnemonic), children: [s1, s2])
            default:
                throw ARM64Error.parse("unknown instruction '\(mnemonic)'")
            }
            current[dest] = rhs
            result = rhs
        }
        guard let root = result else { throw ARM64Error.parse("empty program") }
        return root
    }

    private mutating func resolveRegister(_ reg: UInt32, _ current: inout [UInt32: ClassID], _ inputs: inout [UInt32: ClassID]) -> ClassID {
        if let c = current[reg] { return c }
        if let c = inputs[reg] { return c }
        let node = add(op: .register(reg), children: []); inputs[reg] = node; return node
    }
    private mutating func resolveOperand(_ f: Substring, _ current: inout [UInt32: ClassID], _ inputs: inout [UInt32: ClassID]) throws -> ClassID {
        if f.first == "#" {
            guard let n = Int(f.dropFirst()) else { throw ARM64Error.parse("bad immediate '\(f)'") }
            return add(op: .immediate(n), children: [])
        }
        return resolveRegister(try registerNumber(f), &current, &inputs)
    }
    private mutating func applyShift(_ f: Substring, _ base: ClassID) throws -> ClassID {
        let parts = f.split(separator: " ")
        guard parts.count == 2, parts[1].first == "#", let k = Int(parts[1].dropFirst()) else { throw ARM64Error.parse("bad shift '\(f)'") }
        let immNode = add(op: .immediate(k), children: [])
        switch String(parts[0]) {
        case "lsl": return add(op: .logicalShiftLeft, children: [base, immNode])
        case "lsr": return add(op: .logicalShiftRight, children: [base, immNode])
        default: throw ARM64Error.parse("unsupported shift '\(parts[0])'")
        }
    }
    private func registerNumber(_ f: Substring) throws -> UInt32 {
        guard f.first == "x", let n = UInt32(f.dropFirst()) else { throw ARM64Error.parse("expected register, got '\(f)'") }
        return n
    }
    private func binaryOperation(_ m: String) throws -> Instruction {
        switch m {
        case "add": return .add; case "sub": return .subtract; case "mul": return .multiply
        case "and": return .bitwiseAnd; case "orr": return .bitwiseOr; case "eor": return .bitwiseExclusiveOr
        case "lsl": return .logicalShiftLeft; case "lsr": return .logicalShiftRight
        default: throw ARM64Error.parse("not a binary op '\(m)'")
        }
    }
    private func trim(_ s: Substring) -> Substring {
        var r = s
        while let f = r.first, f == " " || f == "\t" { r = r.dropFirst() }
        while let l = r.last, l == " " || l == "\t" { r = r.dropLast() }
        return r
    }

    /// Reify every class the analysis proved constant into an actual `immediate(k)` node (drives folding).
    @discardableResult
    mutating func reifyConstants() -> Bool {
        var added = false
        for op: Instruction in [.add, .subtract, .multiply, .bitwiseAnd, .bitwiseOr, .bitwiseExclusiveOr,
                                .logicalShiftLeft, .logicalShiftRight, .negate, .bitwiseNot] {
            for cls in classes(withOp: op) {
                guard let value = data(of: cls) else { continue }
                let node = add(op: .immediate(value), children: [])
                if root(of: node) != root(of: cls) { merge(cls, node); added = true }
            }
        }
        if added { rebuild() }
        return added
    }
}

// MARK: - back end: cheapest expression → ARM64 assembly text

private struct Emitter {
    var lines: [String] = []
    var nextTemp = 9                                    // temp result registers x9, x10, …
    var computed: [Term<Instruction>: String] = [:]     // memo — a repeated subterm is emitted once (CSE)
    mutating func freshRegister() -> String { defer { nextTemp += 1 }; return "x\(nextTemp)" }
}

extension EGraph where L == Instruction, A == Folding, S == NoSlots {
    /// Extract the cheapest equivalent term and print it as an ARM64 instruction sequence (the last line holds
    /// the result). Inputs `register(n)` are `xn`; each computed node writes to a fresh temp register.
    mutating func emit(_ cls: ClassID) -> String {
        guard let term = extract(root(of: cls), using: Cost()) else { return "// no finite term" }
        var emitter = Emitter()
        let result = lower(term, &emitter)
        if emitter.lines.isEmpty { return "mov x9, \(result)" }   // a bare input/immediate
        return emitter.lines.joined(separator: "\n")
    }

    /// Emit instructions for `term`, returning the operand (register name or `#imm`) that holds its value.
    /// Memoized: an identical subterm (which the e-graph already shared into one class) is emitted once — CSE.
    private func lower(_ term: Term<Instruction>, _ e: inout Emitter) -> String {
        if let register = e.computed[term] { return register }
        guard case .node(let op, let kids) = term else { return "?" }
        func operand(_ t: Term<Instruction>) -> String { lower(t, &e) }
        // A register-only operand position (mul/madd/msub, shifted-register operands): if the value is an
        // immediate, materialize it with `mov` — ARM64 multiply/shifted forms take registers, not immediates.
        func reg(_ t: Term<Instruction>) -> String {
            let o = lower(t, &e)
            guard o.hasPrefix("#") else { return o }
            let d = e.freshRegister(); e.lines.append("mov \(d), \(o)"); return d
        }
        let result: String
        switch op {
        case .register(let n): result = "x\(n)"
        case .immediate(let v): result = "#\(v)"
        case .multiply:
            let l = reg(kids[0]), r = reg(kids[1])
            let d = e.freshRegister(); e.lines.append("mul \(d), \(l), \(r)"); result = d
        case .multiplyAdd:              // madd rd, rn, rm, ra  =  rn*rm + ra ;  node is a + b*c
            let ra = reg(kids[0]), rn = reg(kids[1]), rm = reg(kids[2])
            let d = e.freshRegister(); e.lines.append("madd \(d), \(rn), \(rm), \(ra)"); result = d
        case .multiplySubtract:         // msub rd, rn, rm, ra  =  ra − rn*rm ;  node is a − b*c
            let ra = reg(kids[0]), rn = reg(kids[1]), rm = reg(kids[2])
            let d = e.freshRegister(); e.lines.append("msub \(d), \(rn), \(rm), \(ra)"); result = d
        case .addShiftedLeft, .subShiftedLeft, .andShiftedLeft, .orrShiftedLeft, .eorShiftedLeft:
            let rn = reg(kids[0]), rm = reg(kids[1]), shift = operand(kids[2])   // <op> rd, rn, rm, lsl #k
            let d = e.freshRegister(); e.lines.append("\(shiftedMnemonic(op)) \(d), \(rn), \(rm), lsl \(shift)"); result = d
        case .negate:     let x = reg(kids[0]); let d = e.freshRegister(); e.lines.append("neg \(d), \(x)"); result = d
        case .bitwiseNot: let x = reg(kids[0]); let d = e.freshRegister(); e.lines.append("mvn \(d), \(x)"); result = d
        default:                        // add/sub/and/orr/eor/lsl/lsr — the second operand may be an immediate
            let l = reg(kids[0]), r = operand(kids[1])
            let d = e.freshRegister(); e.lines.append("\(mnemonic(op)) \(d), \(l), \(r)"); result = d
        }
        e.computed[term] = result
        return result
    }
    private func mnemonic(_ op: Instruction) -> String {
        switch op {
        case .add: return "add"; case .subtract: return "sub"; case .multiply: return "mul"
        case .bitwiseAnd: return "and"; case .bitwiseOr: return "orr"; case .bitwiseExclusiveOr: return "eor"
        case .logicalShiftLeft: return "lsl"; case .logicalShiftRight: return "lsr"
        default: return "?"
        }
    }
    private func shiftedMnemonic(_ op: Instruction) -> String {
        switch op {
        case .addShiftedLeft: return "add"; case .subShiftedLeft: return "sub"
        case .andShiftedLeft: return "and"; case .orrShiftedLeft: return "orr"; case .eorShiftedLeft: return "eor"
        default: return "?"
        }
    }
}

/// Cost function wrapper for extraction (total = this node's latency + children's).
private struct Cost: CostFn {
    typealias L = Instruction
    func cost(_ op: Instruction, children: [Int]) -> Int { instructionLatency(op) + children.reduce(0, +) }
}
