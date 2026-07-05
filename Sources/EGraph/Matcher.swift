// SPDX-License-Identifier: MIT
//
// Matcher.swift — e-matching (the read phase).
//
// FUNDAMENTAL #6: a rule fires wherever its LHS pattern matches. Finding
// those spots is e-matching: for a pattern rooted at `op`, look only at
// classes that actually contain an `op`-node (via `nodesByOp`, ledger
// rule #2 — never scan the whole graph), then match children recursively.
//
// "e-matching" (not plain matching) because a child pattern matches if
// ANY e-node in the child CLASS matches it — a class can hold several
// equal forms. That's why matchChild loops the child class's nodes and
// backtracks (snapshot/restore the Substitution) on failure.
//
// Everything here is `borrowing` (read phase, ledger rule #3): it uses
// `findReadOnly` and never mutates — so the matcher provably cannot
// disturb the graph mid-iteration (read/write phase separation).

extension EGraph where S == NoSlots {

    /// Every match of `pattern` across the graph. The pattern root must
    /// be `.op(...)` (a bare `.meta` root would match everything and
    /// isn't a useful rule LHS).
    public borrowing func matchAll(_ pattern: Pattern<L>) -> [Match<L>] {
        guard case .op(let pOp, let pKids) = pattern else { return [] }

        var results: [Match<L>] = []

        // Candidate classes: only those indexed under this op, canonical-
        // ized and deduped (the index over-approximates after merges).
        var candidates = Set<ClassID>()
        for raw in nodesByOp[pOp] ?? [] { candidates.insert(findReadOnly(raw)) }

        // DETERMINISTIC iteration order: iterating the Set directly is hash-seed-dependent,
        // so match (and thus merge) order varied by seed — the saturation/congruence
        // flakiness. Sort by class id.
        for cls in candidates.sorted(by: { $0.rawValue < $1.rawValue }) {
            for node in classNodes[Int(cls.rawValue)]
            where node.op == pOp && node.children.count == pKids.count {
                var subst = Substitution<L>()
                if matchList(pKids, node.children, &subst) {
                    results.append(Match(rootClass: cls, subst: subst))
                }
            }
        }
        return results
    }

    /// Match a list of child patterns positionally against a list of
    /// child classes. All must match (sharing one growing `Substitution`).
    @usableFromInline
    borrowing func matchList(
        _ pats: [Pattern<L>], _ kids: [ClassID], _ subst: inout Substitution<L>
    ) -> Bool {
        for (p, k) in zip(pats, kids) {
            if !matchChild(p, against: k, &subst) { return false }
        }
        return true
    }

    /// Match one pattern against one child class.
    @usableFromInline
    borrowing func matchChild(
        _ pattern: Pattern<L>, against childClass: ClassID, _ subst: inout Substitution<L>
    ) -> Bool {
        switch pattern {

        case .meta(let m):
            // Bind the meta to the canonical child class. If already
            // bound, the two occurrences must agree (linearity: `?x`
            // appearing twice must match the same class).
            let c = findReadOnly(childClass)
            if let prior = subst[m] { return prior == c }
            subst[m] = c
            return true

        case .op(let pOp, let pKids):
            // e-match: succeed if SOME node in the child class matches.
            let cls = findReadOnly(childClass)
            for node in classNodes[Int(cls.rawValue)]
            where node.op == pOp && node.children.count == pKids.count {
                let snapshot = subst
                if matchList(pKids, node.children, &subst) { return true }
                subst = snapshot   // backtrack
            }
            return false
        }
    }
}
