// SPDX-License-Identifier: MIT
//
// Term.swift — the input/output AST (the edges).
//
// A `Term` is a whole tree (`Op` applied to child Terms, recursively).
// It lives only at the boundary: you `add` a Term IN, and extraction
// hands a Term OUT. Inside the engine everything is `Op` + `ClassID` —
// a Term is shredded into e-nodes on the way in, reassembled on the way
// out. `indirect enum` is fine here: it's an edge type, not per-node hot
// storage.

public indirect enum Term<L: Language>: Sendable, Equatable, Hashable {
    case node(L.Op, [Term<L>])
}

extension EGraph where S == NoSlots {
    /// Add a whole term tree, returning its class. Recursive — a
    /// deep-input iterative variant is a later hardening item.
    public mutating func add(_ term: Term<L>) -> ClassID {
        switch term {
        case .node(let op, let kids):
            var children: [ClassID] = []
            children.reserveCapacity(kids.count)
            for k in kids { children.append(add(k)) }
            return add(op: op, children: children)
        }
    }
}
