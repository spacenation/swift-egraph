// SPDX-License-Identifier: MIT
//
// Lambda — a tiny untyped λ-calculus front-end built on the SLOTTED e-graph.
//
// This is the example that shows why the engine is *slotted*: variables are not operators, they are `.slot`
// child positions, and `λ` binds via `.bind`. The engine then gives, for free, the things a de-Bruijn or
// name-carrying representation makes you implement by hand:
//   • α-equivalence:  "λx. x" and "λy. y" hashcons to the SAME e-class.
//   • capture-avoiding β-reduction (slots are freshened on substitution).
//
// You write terms as ordinary strings, in real λ notation, and this file's own recursive-descent parser turns
// them into e-graph terms — the honest pipeline: source string → parse → e-graph → β-normalize → extract → print.
// β-normalization is BOUNDED (`maxRounds`): an untyped term can diverge (Ω = (λx. x x)(λx. x x)), and the
// engine promises *bounded, non-hanging* work, not totality — so `normalize` returns a `StopReason`.

@_exported import EGraphDSL

/// The object language: two operators. Variables are slots, so they are not represented here. `@Language`
/// derives the `Language` conformance (the `arity(of:)` table) from the `@arity` markers.
@Language
public enum Lambda {
    @arity(1) case lam   // its single child is a `.bind(slot, body)`
    @arity(2) case app   // `app(function, argument)`
}

public enum LambdaError: Error, Equatable {
    case parse(String)   // a message describing what the parser expected
}

/// A λ-calculus evaluator: parse a source string, β-normalize (bounded), print the result.
public struct LambdaEngine {
    public init() {}

    /// Parse `src`, β-normalize up to `maxRounds` passes, and return the printed normal form plus the reason
    /// reduction stopped: `.saturated` (a genuine β-normal form) or `.iterationLimit` (the bound was hit,
    /// e.g. on Ω).
    public func normalize(_ src: String, maxRounds: Int = 1000) throws -> (term: String, stop: StopReason) {
        var g = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
        let root = try g.parse(LambdaTokens(src))
        let stop = g.betaNormalize(appOp: .app, maxRounds: maxRounds)
        return (g.print(root), stop)
    }

    /// True iff two source terms are α-equivalent. Both are parsed into ONE graph; because α-equivalent terms
    /// hashcons to the same e-class, equality is just "same class" — no α-renaming pass in the example.
    public func equal(_ a: String, _ b: String) throws -> Bool {
        var g = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
        let ra = try g.parse(LambdaTokens(a))
        let rb = try g.parse(LambdaTokens(b))
        return g.findReadOnly(ra).classID == g.findReadOnly(rb).classID
    }
}

// MARK: - Parser  (source string → slotted e-graph term)

/// A minimal character cursor over the source. `λ` (U+03BB) and `\` are both accepted for abstraction.
struct LambdaTokens {
    let chars: [Character]
    var pos: Int = 0
    init(_ s: String) { chars = Array(s) }
    var peek: Character? { pos < chars.count ? chars[pos] : nil }
    mutating func advance() { pos += 1 }
    mutating func skipSpace() { while let c = peek, c == " " || c == "\t" || c == "\n" { advance() } }
}

extension EGraph where L == Lambda, S == Slotted {
    /// Parse a whole term and return its class. Grammar (application is left-associative; a λ body extends as
    /// far right as possible; a λ used as an argument must be parenthesised):
    ///   expr := 'λ' name+ '.' expr | app
    ///   app  := atom atom*
    ///   atom := '(' expr ')' | name
    mutating func parse(_ toks: LambdaTokens) throws -> RenamedId {
        var t = toks
        var next: UInt32 = 0
        var scope: [String: [Slot]] = [:]                          // name → stack of slots (innermost last)
        let root = try parseExpr(&t, &scope, &next)
        t.skipSpace()
        guard t.peek == nil else { throw LambdaError.parse("unexpected trailing input at \(t.pos)") }
        guard case .ref(let rid) = root else { throw LambdaError.parse("term is not a closed expression") }
        return rid
    }

    private mutating func parseExpr(_ t: inout LambdaTokens, _ scope: inout [String: [Slot]],
                                    _ next: inout UInt32) throws -> SlotChild {
        t.skipSpace()
        if t.peek == "λ" || t.peek == "\\" { return try parseAbstraction(&t, &scope, &next) }
        return try parseApplication(&t, &scope, &next)
    }

    private mutating func parseAbstraction(_ t: inout LambdaTokens, _ scope: inout [String: [Slot]],
                                   _ next: inout UInt32) throws -> SlotChild {
        t.advance()                                                 // consume λ / backslash
        var bound: [String] = []
        while true {
            t.skipSpace()
            guard let n = parseName(&t) else { break }
            bound.append(n)
        }
        guard !bound.isEmpty else { throw LambdaError.parse("λ needs at least one variable") }
        t.skipSpace()
        guard t.peek == "." else { throw LambdaError.parse("expected '.' after λ-variables at \(t.pos)") }
        t.advance()
        // Push a fresh slot per bound name (supporting shadowing), parse the body, then pop.
        var slots: [Slot] = []
        for n in bound { let s = Slot(next); next += 1; slots.append(s); scope[n, default: []].append(s) }
        let body = try parseExpr(&t, &scope, &next)
        for n in bound { scope[n]?.removeLast() }
        // Fold `λx y. body` into nested single-binder λ's.
        var acc = body
        for s in slots.reversed() { acc = .ref(add(op: .lam, children: [.bind(s, acc)])) }
        return acc
    }

    private mutating func parseApplication(_ t: inout LambdaTokens, _ scope: inout [String: [Slot]],
                                   _ next: inout UInt32) throws -> SlotChild {
        var acc = try parseAtom(&t, &scope, &next)
        while true {
            t.skipSpace()
            guard let c = t.peek, c == "(" || isNameStart(c) else { break }
            let arg = try parseAtom(&t, &scope, &next)
            acc = .ref(add(op: .app, children: [acc, arg]))
        }
        return acc
    }

    private mutating func parseAtom(_ t: inout LambdaTokens, _ scope: inout [String: [Slot]],
                                    _ next: inout UInt32) throws -> SlotChild {
        t.skipSpace()
        if t.peek == "(" {
            t.advance()
            let e = try parseExpr(&t, &scope, &next)
            t.skipSpace()
            guard t.peek == ")" else { throw LambdaError.parse("expected ')' at \(t.pos)") }
            t.advance()
            return e
        }
        guard let n = parseName(&t) else { throw LambdaError.parse("expected a variable or '(' at \(t.pos)") }
        guard let s = scope[n]?.last else { throw LambdaError.parse("unbound variable '\(n)'") }
        return .slot(s)
    }

    private func parseName(_ t: inout LambdaTokens) -> String? {
        guard let c = t.peek, isNameStart(c) else { return nil }
        var s = ""
        while let c = t.peek, isNameCont(c) { s.append(c); t.advance() }
        return s
    }
}

private func isNameStart(_ c: Character) -> Bool { c.isLetter && c != "λ" }
private func isNameCont(_ c: Character) -> Bool { (c.isLetter && c != "λ") || c.isNumber || c == "_" || c == "'" }

// MARK: - Printer  (extracted normal form → λ string)

extension EGraph where L == Lambda, S == Slotted {
    /// Extract the smallest term in `ref`'s class (the β-normal form when one exists) and render it in λ
    /// notation, giving each binder a fresh readable name.
    func print(_ ref: RenamedId) -> String {
        guard let term = extractSlotted(ref) else { return "<no finite term>" }
        var names: [Slot: String] = [:]
        var counter = 0
        func fresh() -> String {
            let base = ["x", "y", "z", "u", "v", "w"]
            let n = base[counter % base.count] + (counter < base.count ? "" : String(counter / base.count))
            counter += 1
            return n
        }
        func render(_ t: SlotTerm<Lambda>, _ prec: Int) -> String {
            switch t {
            case .node(.lam, let kids):
                guard case .bind(let s, let body)? = kids.first else { return "?" }
                let nm = fresh(); names[s] = nm
                let inner = "λ\(nm). \(renderChild(body, 0))"
                return prec > 0 ? "(\(inner))" : inner
            case .node(.app, let kids):
                guard kids.count == 2 else { return "?" }
                let inner = "\(renderChild(kids[0], 1)) \(renderChild(kids[1], 2))"
                return prec > 1 ? "(\(inner))" : inner
            }
        }
        func renderChild(_ c: SlotTermChild<Lambda>, _ prec: Int) -> String {
            switch c {
            case .term(let t): return render(t, prec)
            case .slot(let s): return names[s] ?? "?\(s.rawValue)"
            case .bind(_, let inner): return renderChild(inner, prec)   // only under lam, handled above
            }
        }
        return render(term, 0)
    }
}

// MARK: - Named-variable DSL (programmatic construction)

/// A λ-term in readable named form — an alternative to the string parser for building terms in Swift. Converted
/// to the slotted representation on insertion (the engine mints fresh slots and handles α-equivalence), so you
/// never touch `Slot`/`.bind`/`.slot` by hand.
public indirect enum LambdaTerm {
    case variable(String)
    case lambda(String, LambdaTerm)
    case apply(LambdaTerm, LambdaTerm)
}

extension EGraph where L == Lambda, S == Slotted {
    /// Insert a named λ-term, returning its class. Each binder mints a fresh slot; α-equivalence is automatic.
    public mutating func add(_ expr: LambdaTerm) -> RenamedId {
        var scope: [String: Slot] = [:]
        var alloc = SlotAllocator()
        guard case .ref(let rid) = convertNamed(expr, &scope, &alloc) else {
            preconditionFailure("top-level λ-term must be a lambda or application")
        }
        return rid
    }
    private mutating func convertNamed(_ expr: LambdaTerm, _ scope: inout [String: Slot],
                                       _ alloc: inout SlotAllocator) -> SlotChild {
        switch expr {
        case .variable(let name):
            guard let s = scope[name] else { preconditionFailure("unbound variable \(name)") }
            return .slot(s)
        case .lambda(let name, let body):
            let s = alloc.fresh(); let prior = scope[name]; scope[name] = s
            let b = convertNamed(body, &scope, &alloc); scope[name] = prior
            return .ref(add(op: .lam, children: [.bind(s, b)]))
        case .apply(let f, let x):
            return .ref(add(op: .app, children: [convertNamed(f, &scope, &alloc), convertNamed(x, &scope, &alloc)]))
        }
    }
}
