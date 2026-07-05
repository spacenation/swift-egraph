// SPDX-License-Identifier: MIT
//
// Pattern.swift — the read-phase language.
//
// A `Pattern` is the left-hand side of a rule. It's a tiny AST with one
// extra constructor over a Term — `.meta`, a hole. Matching a pattern
// against the e-graph binds each meta to the CLASS found at that spot.
//
// On the FLAT path a meta binds a `ClassID` — an integer — never a boxed
// child (ledger rule: no slot machinery here). `Pattern` is an `indirect
// enum`, which is fine: it's an edge AST — small, static, built once per
// rule, never per e-node.

public indirect enum Pattern<L: Language>: Sendable {
    /// Match a node with this exact `op` whose children match `[Pattern]`.
    case op(L.Op, [Pattern<L>])
    /// Match anything here, binding the meta to the class found.
    case meta(MetaVar)
}

// MARK: - Substitution

/// The bindings produced by a successful match: each meta → the class it
/// matched. A value type, so the matcher can snapshot/restore it cheaply
/// while backtracking.
public struct Substitution<L: Language>: Sendable {
    @usableFromInline var bindings: [MetaVar: ClassID] = [:]
    @inlinable public init() {}

    @inlinable public subscript(_ m: MetaVar) -> ClassID? {
        get { bindings[m] }
        set { bindings[m] = newValue }
    }
}

// MARK: - Match

/// One match of a pattern: the class its root matched, plus the bindings.
public struct Match<L: Language>: Sendable {
    public let rootClass: ClassID
    public let subst: Substitution<L>
    @inlinable public init(rootClass: ClassID, subst: Substitution<L>) {
        self.rootClass = rootClass
        self.subst = subst
    }
}
