// SPDX-License-Identifier: MIT
//
// Slotted.swift — the slot canonicalization core (#5) + policy (#4/#6).
//
// FUNDAMENTAL #12: α-equivalence becomes STRUCTURAL by relabeling every
// slot to canonical order ($0, $1, …) in DFS first-encounter order, so
// any two α-equivalent nodes produce byte-identical canonical forms (→
// they hashcons to one class). The renaming returned maps the canonical
// FREE slots back to the original context — that's the `Ref` that invokes
// the canonical class where the node lives.

public enum Slotted {

    /// Canonicalize a node's children (the α-equivalence core). Returns
    /// the canonical children and the renaming `canonical-free → context`.
    public static func canonicalize(
        _ children: [SlotChild]
    ) -> (canonical: [SlotChild], toContext: Renaming) {
        var mapping: [Slot: Slot] = [:]      // original context slot → canonical
        var alloc = SlotAllocator()          // hands out $0, $1, …
        var canon: [SlotChild] = []
        canon.reserveCapacity(children.count)
        for c in children { canon.append(canonChild(c, &mapping, &alloc)) }

        // After the walk, `mapping` holds exactly the FREE slots (binders
        // save/restore their entries). Invert it: canonical ↦ context.
        var pairs: [Slot: Slot] = [:]
        for (orig, c) in mapping { pairs[c] = orig }
        return (canon, Renaming(pairs))
    }

    private static func canonChild(
        _ c: SlotChild, _ mapping: inout [Slot: Slot], _ alloc: inout SlotAllocator
    ) -> SlotChild {
        switch c {
        case .slot(let s):
            return .slot(canonSlot(s, &mapping, &alloc))

        case .bind(let bound, let inner):
            let prior = mapping[bound]
            let canonicalBound = alloc.fresh()
            mapping[bound] = canonicalBound
            let canonicalInner = canonChild(inner, &mapping, &alloc)
            mapping[bound] = prior              // nil removes (no shadow)
            return .bind(canonicalBound, canonicalInner)

        case .ref(let rid):
            var newMap: [Slot: Slot] = [:]
            newMap.reserveCapacity(rid.renaming.map.count)
            // DETERMINISTIC: iterate the renaming in a FIXED order (by domain slot). Iterating
            // the dict directly is hash-seed-dependent, and `canonSlot` assigns canonical labels
            // ($0,$1,…) in ENCOUNTER order — so dict order leaked into the canonical form,
            // making canonicalNode (hence congruenceViolations) non-deterministic even within a
            // process (the saturationIsCongruenceClosed flake: two back-to-back scans disagreed).
            for (dom, img) in rid.renaming.map.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                newMap[dom] = canonSlot(img, &mapping, &alloc)
            }
            return .ref(RenamedId(rid.classID, Renaming(newMap)))
        }
    }

    private static func canonSlot(
        _ s: Slot, _ mapping: inout [Slot: Slot], _ alloc: inout SlotAllocator
    ) -> Slot {
        if let c = mapping[s] { return c }
        let c = alloc.fresh()
        mapping[s] = c
        return c
    }
}

// MARK: - SlotPolicy conformance (#4 / #6 / #7)

extension Slotted: SlotPolicy {
    public typealias Child = SlotChild
    public typealias Ref = RenamedId
    public typealias Context = Renaming

    public static func toInternal(_ ref: RenamedId) -> RenamedId { ref }
    public static func fromInternal(_ rid: RenamedId) -> RenamedId { rid }
    public static func classID(of ref: RenamedId) -> ClassID { ref.classID }

    public static func canonicalize(
        _ children: [SlotChild], in uf: borrowing SlottedUnionFind
    ) -> (canonical: [SlotChild], context: Renaming) {
        // 1. resolve each `.ref` class-id through the union-find, composing
        //    renamings across merges. 2. relabel slots to canonical order.
        var resolved: [SlotChild] = []
        resolved.reserveCapacity(children.count)
        for c in children { resolved.append(resolveRefs(c, in: uf)) }
        let (canon, toContext) = canonicalize(resolved)
        return (canon, toContext)
    }

    public static func ref(_ cls: ClassID, _ renaming: Renaming) -> RenamedId {
        RenamedId(cls, renaming)
    }

    public static func classes(in child: SlotChild) -> [ClassID] { child.classes }

    public static func freeSlots(of children: [SlotChild]) -> [Slot] {
        var s = Set<Slot>()
        for c in children { s.formUnion(c.freeSlots) }
        // DETERMINISTIC order: `Array(Set)` is hash-seed-dependent, which made a class's
        // exposed slot interface vary by seed → congruence/matching occasionally misgrouped
        // on large graphs (the `saturationIsCongruenceClosed` flakiness). Sort by slot id.
        return s.sorted { $0.rawValue < $1.rawValue }
    }

    public static func identityContext(forSlots slots: [Slot]) -> Renaming {
        .identity(on: slots)
    }

    public static func translate(_ children: [SlotChild], by witness: Renaming) -> [SlotChild] {
        children.map { translateChild($0, witness) }
    }

    /// Remap a child's free slots through a renaming `w`: `.slot(s) →
    /// w(s)`, `.ref(c, r) → .ref(c, w∘r)`, binders unchanged. Used for
    /// witness-translated migration AND for lifting a class node's children
    /// into a reference's context (the type-checker needs this).
    public static func translateChild(_ c: SlotChild, _ w: Renaming) -> SlotChild {
        switch c {
        case .slot(let s):
            return .slot(w.apply(s) ?? s)
        case .bind(let b, let inner):
            // CAPTURE-AVOIDING: if `w` maps some (free) slot ONTO this binder's slot
            // `b`, applying `w` to the body would make that free reference collide with
            // the bound variable. Freshen `b` first. (Without this, lifting an inner λ
            // whose free slot maps onto its own bound slot conflates the two — e.g.
            // `{a -> {b -> add(a,b)}}(2,3)` wrongly computed add(2,2).)
            if w.map.values.contains(b) {
                var used = Set(w.map.values)
                used.formUnion(w.map.keys)
                used.insert(b)
                for s in inner.allSlots { used.insert(s) }
                var fresh = Slot(b.rawValue &+ 1)
                while used.contains(fresh) { fresh = Slot(fresh.rawValue &+ 1) }
                let freshened = translateChild(inner, Renaming([b: fresh]))
                return .bind(fresh, translateChild(freshened, w))
            }
            return .bind(b, translateChild(inner, w))
        case .ref(let rid):
            // Remap each image slot through `w`, IDENTITY outside `w`'s domain
            // (same convention as `.slot` above). Using `w.compose` here would
            // DROP image slots `w` doesn't cover — e.g. a bound slot being
            // lifted out of a binder — corrupting the term.
            var m: [Slot: Slot] = [:]
            m.reserveCapacity(rid.renaming.map.count)
            for (dom, img) in rid.renaming.map { m[dom] = w.apply(img) ?? img }
            return .ref(RenamedId(rid.classID, Renaming(m)))
        }
    }

    /// Resolve a child's `.ref` class-ids to their roots, composing the
    /// renamings the union-find accumulated across merges.
    static func resolveRefs(_ c: SlotChild, in uf: borrowing SlottedUnionFind) -> SlotChild {
        switch c {
        case .slot:
            return c
        case .bind(let s, let inner):
            return .bind(s, resolveRefs(inner, in: uf))
        case .ref(let rid):
            return .ref(uf.findReadOnly(rid))
        }
    }
}
