// SPDX-License-Identifier: MIT
//
// Logic — a boolean-logic minimizer built on the non-slotted e-graph.
//
// Same shape as the Algebra / ARM64 examples, but here "cost" is GATE COUNT: equality saturation packs a
// boolean expression into every equivalent form, and cost-based extraction pulls out the one with the fewest
// gates. Boolean identities (idempotence, absorption, complement, De Morgan, constant folding) are the rules;
// a leaf input or constant is free, every gate costs one.
//
//   let logic = Logic()
//   logic.minimize("a & a")        // "a"
//   logic.minimize("(a | b) & a")  // "a"      (absorption)
//   logic.minimize("a & !a")       // "0"      (complement)
//   logic.minimize("!(!a)")        // "a"

@_exported import EGraphDSL

/// Boolean gates. `input`/`constant` are leaves; `and`/`or`/`xor`/`not` are gates with a cost of one.
@Language
public enum Gate {
    @arity(0) case input(UInt32)      // a, b, c, … (index 0 = a)
    @arity(0) case constant(Bool)     // 0 / 1
    @arity(2) case and, or, xor
    @arity(1) case not
}

/// Constant propagation: `Data` = the class's known boolean value, or nil.
struct ConstantValue: Analysis {
    typealias L = Gate
    typealias Data = Bool?
    func make(op: L.Op, children: [Data]) -> Data {
        switch op {
        case .constant(let b): return b
        case .input:           return nil
        case .and: return both(children) { $0 && $1 }
        case .or:  return both(children) { $0 || $1 }
        case .xor: return both(children) { $0 != $1 }
        case .not: return children[0].map { !$0 }
        }
    }
    mutating func join(_ into: inout Data, _ other: Data) -> DidChange {
        if into == nil, let o = other { into = o; return .changed }
        return .unchanged
    }
    private func both(_ k: [Data], _ f: (Bool, Bool) -> Bool) -> Data {
        guard let a = k[0], let b = k[1] else { return nil }
        return f(a, b)
    }
}

public enum LogicError: Error, Equatable { case parse(String) }

/// Cost = gate count: a leaf is free, every gate is one.
private struct GateCount: CostFn {
    typealias L = Gate
    func cost(_ op: Gate, children: [Int]) -> Int {
        let here: Int
        switch op { case .input, .constant: here = 0; default: here = 1 }
        return here + children.reduce(0, +)
    }
}

// Typed pattern constructors for the rules.
private let x: Pattern<Gate> = metavariable(0)
private let y: Pattern<Gate> = metavariable(1)
private func t(_ v: Bool) -> Pattern<Gate> { .op(.constant(v), []) }
private func and(_ l: Pattern<Gate>, _ r: Pattern<Gate>) -> Pattern<Gate> { .op(.and, [l, r]) }
private func or(_ l: Pattern<Gate>, _ r: Pattern<Gate>) -> Pattern<Gate> { .op(.or, [l, r]) }
private func xor(_ l: Pattern<Gate>, _ r: Pattern<Gate>) -> Pattern<Gate> { .op(.xor, [l, r]) }
private func not(_ v: Pattern<Gate>) -> Pattern<Gate> { .op(.not, [v]) }

public struct Logic {
    let rules: RuleSet<Gate>

    public init() {
        rules = RuleSet {
            Rewrite("and-idempotent", from: and(x, x), to: x)
            Rewrite("or-idempotent",  from: or(x, x),  to: x)
            Rewrite("and-true",  from: and(x, t(true)),  to: x)
            Rewrite("and-false", from: and(x, t(false)), to: t(false))
            Rewrite("or-true",   from: or(x, t(true)),   to: t(true))
            Rewrite("or-false",  from: or(x, t(false)),  to: x)
            Rewrite("and-complement", from: and(x, not(x)), to: t(false))
            Rewrite("or-complement",  from: or(x, not(x)),  to: t(true))
            Rewrite("double-negation", from: not(not(x)), to: x)
            Rewrite("absorb-or",  from: or(x, and(x, y)),  to: x)   // x | (x & y) = x
            Rewrite("absorb-and", from: and(x, or(x, y)),  to: x)   // x & (x | y) = x
            Rewrite("xor-self",  from: xor(x, x),         to: t(false))
            Rewrite("xor-false", from: xor(x, t(false)),  to: x)
            Rewrite("xor-true",  from: xor(x, t(true)),   to: not(x))
        }
    }

    /// Parse a boolean expression (`a`…`z`, `0`/`1`, `& | ^ !`, parens), minimize it, and print the smallest
    /// equivalent expression.
    public func minimize(_ source: String) throws -> String {
        var g = EGraph<Gate, ConstantValue, NoSlots>(analysis: ConstantValue())
        g.enableAnalysisPropagation()
        let root = try g.lowerProgram(Array(source))
        for _ in 0..<30 { let stop = g.saturate(rules); let grew = g.reifyConstants(); if stop == .saturated && !grew { break } }
        return g.render(root)
    }
}

// MARK: - parser

private struct Cursor {
    let chars: [Character]; var i = 0
    init(_ s: [Character]) { chars = s }
    var peek: Character? { i < chars.count ? chars[i] : nil }
    mutating func advance() { i += 1 }
    mutating func skipWhitespace() { while let p = peek, p == " " || p == "\t" || p == "\n" { advance() } }
}

extension EGraph where L == Gate, A == ConstantValue, S == NoSlots {

    /// Grammar (precedence low→high):  or := xorE ('|' xorE)* ; xorE := andE ('^' andE)* ;
    ///   andE := unary ('&' unary)* ; unary := '!' unary | atom ; atom := letter | '0' | '1' | '(' or ')'
    mutating func lowerProgram(_ source: [Character]) throws -> ClassID {
        var c = Cursor(source)
        let node = try parseOr(&c)
        c.skipWhitespace()
        guard c.peek == nil else { throw LogicError.parse("unexpected input at \(c.i)") }
        return node
    }
    private mutating func parseOr(_ c: inout Cursor) throws -> ClassID {
        var left = try parseXor(&c)
        while true { c.skipWhitespace(); guard c.peek == "|" else { break }; c.advance(); left = add(op: .or, children: [left, try parseXor(&c)]) }
        return left
    }
    private mutating func parseXor(_ c: inout Cursor) throws -> ClassID {
        var left = try parseAnd(&c)
        while true { c.skipWhitespace(); guard c.peek == "^" else { break }; c.advance(); left = add(op: .xor, children: [left, try parseAnd(&c)]) }
        return left
    }
    private mutating func parseAnd(_ c: inout Cursor) throws -> ClassID {
        var left = try parseUnary(&c)
        while true { c.skipWhitespace(); guard c.peek == "&" else { break }; c.advance(); left = add(op: .and, children: [left, try parseUnary(&c)]) }
        return left
    }
    private mutating func parseUnary(_ c: inout Cursor) throws -> ClassID {
        c.skipWhitespace()
        if c.peek == "!" { c.advance(); return add(op: .not, children: [try parseUnary(&c)]) }
        return try parseAtom(&c)
    }
    private mutating func parseAtom(_ c: inout Cursor) throws -> ClassID {
        c.skipWhitespace()
        guard let p = c.peek else { throw LogicError.parse("unexpected end of input") }
        if p == "(" {
            c.advance(); let inner = try parseOr(&c); c.skipWhitespace()
            guard c.peek == ")" else { throw LogicError.parse("expected ')'") }
            c.advance(); return inner
        }
        if p == "0" { c.advance(); return add(op: .constant(false), children: []) }
        if p == "1" { c.advance(); return add(op: .constant(true), children: []) }
        if p.isLetter { c.advance(); return add(op: .input(UInt32(p.asciiValue! - Character("a").asciiValue!)), children: []) }
        throw LogicError.parse("unexpected '\(p)' at \(c.i)")
    }

    /// Reify every class proven constant into a `constant` node (drives folding).
    @discardableResult
    mutating func reifyConstants() -> Bool {
        var added = false
        for op: Gate in [.and, .or, .xor, .not] {
            for cls in classes(withOp: op) {
                guard let value = data(of: cls) else { continue }
                let node = add(op: .constant(value), children: [])
                if root(of: node) != root(of: cls) { merge(cls, node); added = true }
            }
        }
        if added { rebuild() }
        return added
    }

    /// Extract the fewest-gate equivalent logic and print it.
    mutating func render(_ cls: ClassID) -> String {
        guard let term = extract(root(of: cls), using: GateCount()) else { return "<none>" }
        return show(term, 0)
    }
    private func show(_ term: Term<Gate>, _ prec: Int) -> String {
        guard case .node(let op, let kids) = term else { return "?" }
        func infix(_ sym: String, _ p: Int) -> String {
            let s = "\(show(kids[0], p)) \(sym) \(show(kids[1], p + 1))"
            return p < prec ? "(\(s))" : s
        }
        switch op {
        case .input(let n): return String(Character(UnicodeScalar(UInt8(97 + n))))
        case .constant(let b): return b ? "1" : "0"
        case .and: return infix("&", 3)
        case .xor: return infix("^", 2)
        case .or:  return infix("|", 1)
        case .not: return "!\(show(kids[0], 4))"
        }
    }
}
