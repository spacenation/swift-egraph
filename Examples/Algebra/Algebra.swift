// SPDX-License-Identifier: MIT
//
// Algebra — a tiny expression optimizer + linear-equation solver built on the NON-slotted e-graph.
//
// This is the example that shows the two features a plain (binder-free) e-graph is famous for:
//   • an ANALYSIS (constant folding) that computes a fact about each e-class bottom-up, and
//   • COST-BASED EXTRACTION: saturation packs every equivalent form of an expression into ONE e-class, and a
//     cost function then pulls out the CHEAPEST one (strength reduction: `x * 2` and `x << 1` are equal, and a
//     cost model where a shift is cheaper than a multiply extracts `x << 1`).
//
// You write expressions/equations as plain strings; this file's own recursive-descent parser turns them into
// e-graph terms. Rewrite rules are written with the typesafe `RuleSet` builder (see `AlgebraEngine`); string rules are also
// supported via `parseRule`. Honest pipeline, end to end. Because equal forms share a class, permutative rules
// (commutativity, associativity) SATURATE instead of looping — the e-graph tames them.

@_exported import EGraphDSL

/// The object language. Binary operators are arity 2; `num`/`x` are leaves. `@Language` derives the
/// `Language` conformance (the `arity(of:)` table) from the `@arity` markers.
@Language
public enum Algebra {
    @arity(0) case number(Int)   // an integer literal
    @arity(0) case x          // the single unknown
    @arity(2) case add, subtract, multiply, divide, shiftLeft, equals
}

/// Constant folding as an `Analysis`: `Data` = the class's known integer value, or nil if it isn't (yet) known
/// to be constant. A leaf `number(n)` is `n`; a binary op of two knowns folds; anything touching `x` is nil.
/// Division folds only when it is EXACT (nonzero divisor, no remainder), so the value stays an integer.
struct ConstantFolding: Analysis {
    typealias L = Algebra
    typealias Data = Int?

    func make(op: L.Op, children: [Data]) -> Data {
        switch op {
        case .number(let n): return n
        case .x:          return nil
        case .add: return fold(children) { $0 &+ $1 }
        case .subtract: return fold(children) { $0 &- $1 }
        case .multiply: return fold(children) { $0 &* $1 }
        case .shiftLeft: return fold(children) { $0 << $1 }
        case .divide: guard let a = children[0], let b = children[1], b != 0, a % b == 0 else { return nil }; return a / b
        case .equals:  return nil
        }
    }
    mutating func join(_ into: inout Data, _ other: Data) -> DidChange {
        if into == nil, let o = other { into = o; return .changed }
        return .unchanged
    }
    private func fold(_ children: [Data], _ f: (Int, Int) -> Int) -> Data {
        guard let a = children[0], let b = children[1] else { return nil }
        return f(a, b)
    }
}

public enum AlgebraError: Error, Equatable {
    case parse(String)
}

/// Cost model for extraction: a shift is cheaper than an add/sub, which are cheaper than a multiply/divide.
/// Leaves are free. This is what makes `optimize` prefer `x << 1` over `x * 2`.
private func nodeCost(_ op: Algebra) -> Int {
    switch op {
    case .number, .x, .equals: return 0
    case .shiftLeft:          return 1
    case .add, .subtract:    return 2
    case .multiply, .divide:    return 4
    }
}

// Readable typed pattern constructors for Algebra's operators, so rules read like the math. Each enforces its
// operator's arity by its own signature (`add` takes exactly two patterns), and the operator name is
// compile-checked. `a`/`b`/`c` are pattern metavariables.
private let a: Pattern<Algebra> = metavariable(0)
private let b: Pattern<Algebra> = metavariable(1)
private let c: Pattern<Algebra> = metavariable(2)
private func number(_ n: Int) -> Pattern<Algebra> { .op(.number(n), []) }
private func add(_ l: Pattern<Algebra>, _ r: Pattern<Algebra>) -> Pattern<Algebra> { .op(.add, [l, r]) }
private func subtract(_ l: Pattern<Algebra>, _ r: Pattern<Algebra>) -> Pattern<Algebra> { .op(.subtract, [l, r]) }
private func multiply(_ l: Pattern<Algebra>, _ r: Pattern<Algebra>) -> Pattern<Algebra> { .op(.multiply, [l, r]) }
private func divide(_ l: Pattern<Algebra>, _ r: Pattern<Algebra>) -> Pattern<Algebra> { .op(.divide, [l, r]) }
private func shiftLeft(_ l: Pattern<Algebra>, _ r: Pattern<Algebra>) -> Pattern<Algebra> { .op(.shiftLeft, [l, r]) }
private func equals(_ l: Pattern<Algebra>, _ r: Pattern<Algebra>) -> Pattern<Algebra> { .op(.equals, [l, r]) }

/// An algebra engine: parse a string, saturate the relevant rules, fold constants, and extract/print.
public struct AlgebraEngine {
    // The rewrite rules, built once with the typesafe `RuleSet` result-builder (operator names + arity checked
    // by the compiler). (String rules are also supported — see `parseRule` — for when rules come from data.)
    let optimizeRules: RuleSet<Algebra>
    let solveRules: RuleSet<Algebra>

    public init() {
        optimizeRules = RuleSet {
            Rewrite("multiply-by-2", from: multiply(a, number(2)), to: shiftLeft(a, number(1)))
            Rewrite("multiply-by-4", from: multiply(a, number(4)), to: shiftLeft(a, number(2)))
            Rewrite("multiply-by-8", from: multiply(a, number(8)), to: shiftLeft(a, number(3)))
            Rewrite("add-zero", from: add(a, number(0)), to: a)
            Rewrite("zero-add", from: add(number(0), a), to: a)
            Rewrite("multiply-by-1", from: multiply(a, number(1)), to: a)
            Rewrite("multiply-by-0", from: multiply(a, number(0)), to: number(0))
            Rewrite("subtract-zero", from: subtract(a, number(0)), to: a)
        }
        // Solving: move a summand / factor across `=` (each step is SOUND for any subterm — subtract/divide both
        // sides — no analysis guard needed; the e-graph explores every rearrangement, folds constants, and
        // extraction reads off the `x = <constant>` representative).
        solveRules = RuleSet {
            Rewrite("move-addend-right", from: equals(add(a, b), c), to: equals(a, subtract(c, b)))
            Rewrite("move-addend-left", from: equals(add(a, b), c), to: equals(b, subtract(c, a)))
            Rewrite("move-subtrahend", from: equals(subtract(a, b), c), to: equals(a, add(c, b)))
            Rewrite("divide-right", from: equals(multiply(a, b), c), to: equals(a, divide(c, b)))
            Rewrite("divide-left", from: equals(multiply(a, b), c), to: equals(b, divide(c, a)))
        }
    }

    /// Optimize an expression: extract the cheapest equivalent form (strength reduction).
    public func optimize(_ src: String) throws -> String {
        var g = EGraph<Algebra, ConstantFolding, NoSlots>(analysis: ConstantFolding())
        g.enableAnalysisPropagation()
        let root = try g.lowerProgram(Array(src))
        _ = g.saturate(optimizeRules)
        g.reifyConstants()
        return g.render(root)
    }

    /// Simplify: constant-fold + apply identities, extract the smallest form.
    public func simplify(_ src: String) throws -> String {
        var g = EGraph<Algebra, ConstantFolding, NoSlots>(analysis: ConstantFolding())
        g.enableAnalysisPropagation()
        let root = try g.lowerProgram(Array(src))
        for _ in 0..<20 { _ = g.saturate(optimizeRules); if !g.reifyConstants() { break } }
        return g.render(root)
    }

    /// Solve a linear equation `… = …` for `x`, returning e.g. "x = 2".
    public func solve(_ src: String) throws -> String {
        var g = EGraph<Algebra, ConstantFolding, NoSlots>(analysis: ConstantFolding())
        g.enableAnalysisPropagation()
        let root = try g.lowerProgram(Array(src))
        for _ in 0..<30 { let stop = g.saturate(solveRules); let grew = g.reifyConstants(); if stop == .saturated && !grew { break } }
        guard let k = g.solvedValue(root) else { throw AlgebraError.parse("could not isolate x") }
        return "x = \(k)"
    }
}

// MARK: - AST + parser (shared by programs and rules)

indirect enum AlgebraSyntax {
    case number(Int)
    case x
    case meta(String)                 // `?name` — only valid in a rule
    case bin(Algebra, AlgebraSyntax, AlgebraSyntax)
}

/// A minimal character cursor.
private struct Cursor {
    let c: [Character]; var i = 0
    init(_ chars: [Character]) { c = chars }
    var peek: Character? { i < c.count ? c[i] : nil }
    func peek2(_ s: String) -> Bool { let a = Array(s); guard i + a.count <= c.count else { return false }; return Array(c[i..<i+a.count]) == a }
    mutating func advance(_ n: Int = 1) { i += n }
    mutating func skipWhitespace() { while let p = peek, p == " " || p == "\t" || p == "\n" { advance() } }
}

extension EGraph where L == Algebra, A == ConstantFolding, S == NoSlots {

    /// Parse a program string into the graph, returning its class. `?meta` is rejected (programs are concrete).
    mutating func lowerProgram(_ chars: [Character]) throws -> ClassID {
        var cur = Cursor(chars)
        let ast = try parseEq(&cur)
        cur.skipWhitespace(); guard cur.peek == nil else { throw AlgebraError.parse("trailing input at \(cur.i)") }
        return try lower(ast)
    }
    private mutating func lower(_ a: AlgebraSyntax) throws -> ClassID {
        switch a {
        case .number(let n): return add(op: .number(n), children: [])
        case .x:          return add(op: .x, children: [])
        case .meta:       throw AlgebraError.parse("a metavariable is not allowed in a program")
        case .bin(let op, let l, let r): return add(op: op, children: [try lower(l), try lower(r)])
        }
    }

    /// Parse a `"lhs => rhs"` rule string into a `Rule<Algebra>` (metavariables shared across both sides).
    func parseRule(_ s: String) throws -> Rule<Algebra> {
        let chars = Array(s)
        guard let arrow = splitArrow(chars) else { throw AlgebraError.parse("rule needs '=>'") }
        var lc = Cursor(Array(chars[0..<arrow])); let lhs = try parseEq(&lc)
        var rc = Cursor(Array(chars[(arrow + 2)...])); let rhs = try parseEq(&rc)
        var metas: [String: Int] = [:]
        return Rule(s, lowerPattern(lhs, &metas), into: lowerPattern(rhs, &metas))
    }
    private func lowerPattern(_ a: AlgebraSyntax, _ metas: inout [String: Int]) -> Pattern<Algebra> {
        switch a {
        case .number(let n): return .op(.number(n), [])
        case .x:          return .op(.x, [])
        case .meta(let name):
            let id = metas[name] ?? { let i = metas.count; metas[name] = i; return i }()
            return .meta(MetaVar(UInt32(id)))
        case .bin(let op, let l, let r): return .op(op, [lowerPattern(l, &metas), lowerPattern(r, &metas)])
        }
    }

    // grammar:  eq := addsub ('=' addsub)? ;  addsub := muldiv (('+'|'-') muldiv)* ;
    //           muldiv := shift (('*'|'/') shift)* ;  shift := atom ('<<' atom)* ;
    //           atom := number | 'x' | '?'name | '(' eq ')'
    private func parseEq(_ c: inout Cursor) throws -> AlgebraSyntax {
        let l = try parseAddSub(&c); c.skipWhitespace()
        if c.peek == "=" { c.advance(); let r = try parseAddSub(&c); return .bin(.equals, l, r) }
        return l
    }
    private func parseAddSub(_ c: inout Cursor) throws -> AlgebraSyntax {
        var l = try parseMulDiv(&c)
        while true {
            c.skipWhitespace()
            guard let p = c.peek, (p == "+" || p == "-") else { break }
            c.advance(); let r = try parseMulDiv(&c); l = .bin(p == "+" ? .add : .subtract, l, r)
        }
        return l
    }
    private func parseMulDiv(_ c: inout Cursor) throws -> AlgebraSyntax {
        var l = try parseShift(&c)
        while true {
            c.skipWhitespace()
            guard let p = c.peek, p == "*" || p == "/" else { break }
            c.advance(); let r = try parseShift(&c); l = .bin(p == "*" ? .multiply : .divide, l, r)
        }
        return l
    }
    private func parseShift(_ c: inout Cursor) throws -> AlgebraSyntax {
        var l = try parseAtom(&c)
        while true { c.skipWhitespace(); guard c.peek2("<<") else { break }; c.advance(2); let r = try parseAtom(&c); l = .bin(.shiftLeft, l, r) }
        return l
    }
    private func parseAtom(_ c: inout Cursor) throws -> AlgebraSyntax {
        c.skipWhitespace()
        guard let p = c.peek else { throw AlgebraError.parse("unexpected end of input") }
        if p == "(" { c.advance(); let e = try parseEq(&c); c.skipWhitespace(); guard c.peek == ")" else { throw AlgebraError.parse("expected ')'") }; c.advance(); return e }
        if p == "?" { c.advance(); return .meta(try name(&c)) }
        if p == "x", !(c.i + 1 < c.c.count && isNameCont(c.c[c.i + 1])) { c.advance(); return .x }
        if p == "-" || p.isNumber {
            var s = ""; if p == "-" { s.append(p); c.advance() }
            while let d = c.peek, d.isNumber { s.append(d); c.advance() }
            guard let n = Int(s) else { throw AlgebraError.parse("bad number '\(s)'") }
            return .number(n)
        }
        throw AlgebraError.parse("unexpected '\(p)' at \(c.i)")
    }
    private func name(_ c: inout Cursor) throws -> String {
        var s = ""; while let d = c.peek, isNameCont(d) { s.append(d); c.advance() }
        guard !s.isEmpty else { throw AlgebraError.parse("expected a name after '?'") }
        return s
    }
}

private func isNameCont(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
private func splitArrow(_ c: [Character]) -> Int? {
    var i = 0; while i + 1 < c.count { if c[i] == "=" && c[i + 1] == ">" { return i }; i += 1 }; return nil
}

// MARK: - constant reification + solved-form read-out + printer

extension EGraph where L == Algebra, A == ConstantFolding, S == NoSlots {

    /// Reify every class the analysis knows to be a constant `K` into an actual `number(K)` node (and merge), so a
    /// folded value like `subtract(number(7), number(3))` becomes `number(4)` — a term rules and extraction can use. Returns
    /// whether it added anything (drives the saturate/fold fixpoint loop). This is the Analysis put to work.
    @discardableResult
    mutating func reifyConstants() -> Bool {
        var added = false
        for op: Algebra in [.add, .subtract, .multiply, .divide, .shiftLeft] {
            for cls in classes(withOp: op) {
                guard let k = data(of: cls) else { continue }
                let nk = add(op: .number(k), children: [])
                if root(of: nk) != root(of: cls) { merge(cls, nk); added = true }
            }
        }
        if added { rebuild() }
        return added
    }

    /// If `root`'s class holds an `equals(x, number(K))` (in either order), return `K`.
    func solvedValue(_ root: ClassID) -> Int? {
        let xCls = classes(withOp: .x).first.map { self.root(of: $0) }
        for node in nodes(of: root) where node.op == .equals && node.children.count == 2 {
            let l = self.root(of: node.children[0]), r = self.root(of: node.children[1])
            if l == xCls, let k = data(of: r) { return k }
            if r == xCls, let k = data(of: l) { return k }
        }
        return nil
    }

    /// Extract the cheapest equivalent term and render it in infix notation.
    mutating func render(_ cls: ClassID) -> String {
        guard let term = extract(root(of: cls), using: AlgebraCost()) else { return "<none>" }
        return show(term, 0)
    }
    private func show(_ t: Term<Algebra>, _ prec: Int) -> String {
        guard case .node(let op, let k) = t else { return "?" }
        func infix(_ sym: String, _ p: Int) -> String {
            let s = "\(show(k[0], p)) \(sym) \(show(k[1], p + 1))"
            return p < prec ? "(\(s))" : s
        }
        switch op {
        case .number(let n): return "\(n)"
        case .x:          return "x"
        case .add: return infix("+", 1)
        case .subtract: return infix("-", 1)
        case .multiply: return infix("*", 2)
        case .divide: return infix("/", 2)
        case .shiftLeft: return infix("<<", 2)
        case .equals:  return "\(show(k[0], 0)) = \(show(k[1], 0))"
        }
    }
}

// Cost extraction wants a `CostFn`; wrap `nodeCost` into one (total = local + children).
private struct AlgebraCost: CostFn {
    typealias L = Algebra
    func cost(_ op: Algebra, children: [Int]) -> Int { nodeCost(op) + children.reduce(0, +) }
}
