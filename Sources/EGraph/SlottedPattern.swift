// SPDX-License-Identifier: MIT
//
// SlottedPattern.swift — declarative patterns over slotted terms (#1).
//
// The general slotted matcher: a pattern can match an op, a binder, a slot
// reference, or bind a meta to whatever child it finds. Descending into a
// `.ref` child translates that class's stored node into the matching
// context via the ref's renaming (`Slotted.translateChild`) — so pattern
// slots bind to the context's actual slots consistently.
//
// This generalizes the targeted β-redex finder: e.g. the β LHS is
//   app( lam(bind ?s. ?body), ?arg )

public indirect enum SlottedPattern<L: Language>: Sendable {
    /// Match a class containing an `op` node whose children match.
    case op(L.Op, [SlottedPattern<L>])
    /// Match a binder; bind the pattern slot to the actual bound slot.
    case bind(Slot, SlottedPattern<L>)
    /// Match a slot reference equal to the (already-bound) pattern slot.
    case slot(Slot)
    /// Match anything here, binding the meta to the child found.
    case meta(MetaVar)
}

public struct SlottedSubstitution<L: Language>: Sendable {
    @usableFromInline var metas: [MetaVar: SlotChild] = [:]
    @usableFromInline var slots: [Slot: Slot] = [:]
    @inlinable public init() {}
    @inlinable public subscript(_ m: MetaVar) -> SlotChild? { metas[m] }
    /// The actual slot a pattern slot bound to.
    @inlinable public func actualSlot(_ s: Slot) -> Slot? { slots[s] }
}

public struct SlottedMatch<L: Language>: Sendable {
    public let rootClass: ClassID
    public let subst: SlottedSubstitution<L>
}

extension EGraph where S == Slotted {

    /// Every match of `pattern` across the graph (root must be `.op`).
    public func matchAllSlotted(_ pattern: SlottedPattern<L>) -> [SlottedMatch<L>] {
        guard case .op(let pOp, _) = pattern else { return [] }
        var results: [SlottedMatch<L>] = []
        for cls in classes(withOp: pOp) { results.append(contentsOf: matchPatternAt(pattern, cls)) }
        return results
    }

    /// Match `pattern`'s head op against the nodes of a single (root) class.
    func matchPatternAt(_ pattern: SlottedPattern<L>, _ cls: ClassID) -> [SlottedMatch<L>] {
        guard case .op(let pOp, let pKids) = pattern else { return [] }
        var results: [SlottedMatch<L>] = []
        for node in classNodes[Int(cls.rawValue)]
        where node.op == pOp && node.children.count == pKids.count {
            var subst = SlottedSubstitution<L>()
            if matchKids(pKids, node.children, &subst) {
                results.append(SlottedMatch(rootClass: cls, subst: subst))
            }
        }
        return results
    }

    /// Match `pattern` against ONE specific node of `cls` (node-granular). Re-matches only the
    /// consumer nodes a change touched — not all O(N) equal nodes a class may have accreted.
    func matchPatternAtNode(_ pattern: SlottedPattern<L>, _ node: ENode<L, S>, _ cls: ClassID) -> SlottedMatch<L>? {
        guard case .op(let pOp, let pKids) = pattern, node.op == pOp, node.children.count == pKids.count else { return nil }
        var subst = SlottedSubstitution<L>()
        if matchKids(pKids, node.children, &subst) { return SlottedMatch(rootClass: cls, subst: subst) }
        return nil
    }

    func matchKids(
        _ pats: [SlottedPattern<L>], _ kids: [SlotChild], _ subst: inout SlottedSubstitution<L>
    ) -> Bool {
        for (p, c) in zip(pats, kids) where !matchChild(p, c, &subst) { return false }
        return true
    }

    func matchChild(
        _ pat: SlottedPattern<L>, _ child: SlotChild, _ subst: inout SlottedSubstitution<L>
    ) -> Bool {
        switch pat {
        case .meta(let m):
            if let prior = subst.metas[m] { return prior == child }
            subst.metas[m] = child
            return true

        case .slot(let ps):
            guard case .slot(let actual) = child else { return false }
            if let prior = subst.slots[ps] { return prior == actual }
            subst.slots[ps] = actual
            return true

        case .bind(let ps, let inner):
            guard case .bind(let actual, let actualInner) = child else { return false }
            if let prior = subst.slots[ps] {
                if prior != actual { return false }
            } else {
                subst.slots[ps] = actual
            }
            return matchChild(inner, actualInner, &subst)

        case .op(let o, let kids):
            // An op pattern matches a `.ref` whose class holds an `o` node.
            guard case .ref(let rid) = child else { return false }
            let cls = uf.root(of: rid.classID)
            for node in classNodes[Int(cls.rawValue)]
            where node.op == o && node.children.count == kids.count {
                let snapshot = subst
                var ok = true
                for (k, c) in zip(kids, node.children) {
                    // translate the class-vocab child into the matching context
                    let translated = Slotted.translateChild(c, rid.renaming)
                    if !matchChild(k, translated, &subst) { ok = false; break }
                }
                if ok { return true }
                subst = snapshot   // backtrack
            }
            return false
        }
    }
}
