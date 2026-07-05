// SPDX-License-Identifier: MIT
//
// Rule.swift — an equality, as data.
//
// FUNDAMENTAL #7: a rule is `LHS ≡ RHS`. The engine finds every place the
// LHS matches (the matcher), instantiates the RHS under those bindings,
// and merges the two. Rules are the ONLY thing that creates equalities
// beyond hashcons sharing — and they're plain data, which is what lets
// one engine become any language/backend (different rule book → different
// behaviour, same engine).

public struct Rule<L: Language>: Sendable {
    public let name: String
    public let lhs: Pattern<L>
    public let rhs: Pattern<L>
    @inlinable public init(_ name: String, _ lhs: Pattern<L>, into rhs: Pattern<L>) {
        self.name = name
        self.lhs = lhs
        self.rhs = rhs
    }
}

// MARK: - RHS instantiation

extension EGraph where S == NoSlots {
    /// Build the term described by `pattern` under `subst`, returning its
    /// class. `.meta` resolves to the bound class; `.op` instantiates its
    /// children then `add`s the node (hashconsed). Returns nil only if a
    /// meta is unbound (a malformed rule whose RHS metas ⊄ LHS metas).
    @discardableResult
    mutating func instantiate(_ pattern: Pattern<L>, _ subst: Substitution<L>) -> ClassID? {
        switch pattern {
        case .meta(let m):
            return subst[m]
        case .op(let op, let kids):
            var children: [ClassID] = []
            children.reserveCapacity(kids.count)
            for k in kids {
                guard let c = instantiate(k, subst) else { return nil }
                children.append(c)
            }
            return add(op: op, children: children)
        }
    }
}

// MARK: - Slotted rules

/// A slotted equality `LHS ≡ RHS` over `SlottedPattern`s — the binder-aware
/// counterpart of `Rule`. (β itself is NOT a static rule — its RHS needs
/// substitution; use `betaNormalize`. Static slotted rules are structural
/// rearrangements over matched metas/slots.)
public struct SlottedRule<L: Language>: Sendable {
    public let name: String
    public let lhs: SlottedPattern<L>
    public let rhs: SlottedPattern<L>
    @inlinable public init(_ name: String, _ lhs: SlottedPattern<L>, into rhs: SlottedPattern<L>) {
        self.name = name
        self.lhs = lhs
        self.rhs = rhs
    }
}

extension EGraph where S == Slotted {
    /// Build the slotted term `pattern` describes under `subst`. `.meta`
    /// resolves to the bound child; `.slot`/`.bind` resolve a pattern slot to
    /// the actual slot it matched; `.op` instantiates children then `add`s the
    /// node. Returns nil only if a meta is unbound.
    @discardableResult
    mutating func instantiate(_ pattern: SlottedPattern<L>, _ subst: SlottedSubstitution<L>) -> SlotChild? {
        switch pattern {
        case .meta(let m):
            return subst[m]
        case .slot(let ps):
            return .slot(subst.actualSlot(ps) ?? ps)
        case .bind(let ps, let inner):
            guard let body = instantiate(inner, subst) else { return nil }
            return .bind(subst.actualSlot(ps) ?? ps, body)
        case .op(let op, let kids):
            var children: [SlotChild] = []
            children.reserveCapacity(kids.count)
            for k in kids {
                guard let c = instantiate(k, subst) else { return nil }
                children.append(c)
            }
            return .ref(add(op: op, children: children))
        }
    }
}
