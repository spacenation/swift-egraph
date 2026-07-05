// SPDX-License-Identifier: MIT
//
// SlottedUnionFind.swift — equality for slotted classes (#7).
//
// FUNDAMENTAL #13: a slotted class has a SLOT INTERFACE (its free vars in
// canonical form). Merging two classes needs a RENAMING WITNESS saying
// how one interface maps onto the other. Each parent edge stores such a
// renaming; resolving composes them along the path, so a class invoked under
// a renaming resolves to its root invoked under the COMPOSED renaming.
//
// This ONE structure serves both policies: `NoSlots` makes every class
// interface empty and every witness the empty renaming (which composes to
// a no-op, no allocations), recovering a plain union-find. `Slotted` uses
// real interfaces and witnesses.
//
// O(N) READS (the seed-compile fix). token_count(lex("a"·N)) builds O(N)-deep
// merge chains; a non-compressing `root`/`findReadOnly` walks the full depth on
// every fact/natValue read → O(N²) (measured 7.6×/doubling). The classic fix is
// path compression, but the read accessors are NON-MUTATING (called from
// extraction/show/fact). We make compression possible from a non-mutating method
// by holding the mutable columns behind a `final class` (`UnionFindStore`): re-pointing a
// node at its root mutates the referenced object, not `self`, so it needs no
// `mutating`. Compression is BENIGN (never changes any root, only flattens), so a
// shared store may be compressed in place. STRUCTURAL mutations (`makeSet`,
// `union`) COW-guard the store (`isKnownUniquelyReferenced`) so a value-copied
// union-find (e.g. `proofConverts`' scratch graph) diverges cleanly on its first
// real mutation. Net: reads are amortized O(α), value semantics preserved, and the
// survivor direction is UNCHANGED (no matcher perturbation).

/// Mutable union-find columns, held by reference so benign path-compression can run
/// from non-mutating reads. COW'd by `SlottedUnionFind.ensureUnique` before any
/// structural mutation, preserving the value semantics of the enclosing struct.
@usableFromInline final class UnionFindStore {
    /// parent[i] = the class i links to (i itself ⇔ root).
    @usableFromInline var parent: ContiguousArray<UInt32>
    /// renaming from i's slots → parent[i]'s slots (identity for a root).
    @usableFromInline var parentRenaming: ContiguousArray<Renaming>
    /// i's canonical slot interface.
    @usableFromInline var slotsOf: ContiguousArray<[Slot]>

    @inlinable init(parent: ContiguousArray<UInt32>,
                    parentRenaming: ContiguousArray<Renaming>,
                    slotsOf: ContiguousArray<[Slot]>) {
        self.parent = parent
        self.parentRenaming = parentRenaming
        self.slotsOf = slotsOf
    }
    /// Shallow copy — the three columns are COW arrays, so this shares their buffers
    /// until the first element write (which array-COW then isolates).
    @inlinable func copy() -> UnionFindStore {
        UnionFindStore(parent: parent, parentRenaming: parentRenaming, slotsOf: slotsOf)
    }
}

public struct SlottedUnionFind {
    @usableFromInline var store = UnionFindStore(parent: [], parentRenaming: [], slotsOf: [])

    @inlinable public init() {}
    @inlinable public var count: Int { store.parent.count }

    /// COW the store before a STRUCTURAL mutation, so a value-copied union-find does
    /// not share root changes. Benign compression does NOT call this (sharing flattening
    /// across copies is harmless — it never changes a query result).
    @inlinable mutating func ensureUnique() {
        if !isKnownUniquelyReferenced(&store) { store = store.copy() }
    }

    /// A fresh class with the given canonical slot interface.
    @inlinable public mutating func makeSet(slots: [Slot]) -> ClassID {
        ensureUnique()
        let id = UInt32(store.parent.count)
        store.parent.append(id)
        store.parentRenaming.append(.identity(on: slots))
        store.slotsOf.append(slots)
        return ClassID(id)
    }

    /// The canonical slot interface of class `c`.
    @inlinable public func slots(of c: ClassID) -> [Slot] { store.slotsOf[Int(c.rawValue)] }

    /// FULL path compression with renaming maintenance — the ONE resolution primitive.
    /// Walks `start`'s parent chain to the root, then re-points EVERY node on the path
    /// straight at the root under its composed (node→root) renaming (§7 of the
    /// seed-compile handoff; verified renaming-correct, 75/75). Returns the root id.
    ///
    /// BENIGN: roots are unchanged, so this is safe to run from non-mutating reads and on
    /// a shared store (it only flattens; closed classes get identity renamings for free).
    /// Compose convention: `a.compose(b) = a ∘ b` — for `a: B→C, b: A→B` yields `A→C`.
    @inlinable func compressToRoot(_ start: UInt32) -> UInt32 {
        if store.parent[Int(start)] == start { return start }   // already a root
        var c = start
        var path: [(UInt32, Renaming)] = []
        while store.parent[Int(c)] != c {
            path.append((c, store.parentRenaming[Int(c)]))      // c → parent[c]
            c = store.parent[Int(c)]
        }
        let root = c
        var toRoot = Renaming.identity(on: store.slotsOf[Int(root)])     // root → root
        for (node, edge) in path.reversed() {                            // closest-to-root → start
            toRoot = toRoot.compose(edge)                                // node→root = (parent→root) ∘ (node→parent)
            store.parent[Int(node)] = root
            store.parentRenaming[Int(node)] = toRoot
        }
        return root
    }

    /// Root class id of `c`, ignoring renamings (for indexing class arrays).
    /// Compresses on the way (amortized O(α)).
    @inlinable public func root(of c: ClassID) -> ClassID {
        ClassID(compressToRoot(c.rawValue))
    }

    /// Resolve `rid` to its root, composing renamings. Compresses on the way; callable
    /// from read-only contexts (mutates the referenced store, not `self`).
    @inlinable public func findReadOnly(_ rid: RenamedId) -> RenamedId {
        let start = rid.classID.rawValue
        if store.parent[Int(start)] == start { return rid }     // already a root
        let root = compressToRoot(start)
        // After compression, parentRenaming[start] = start→root.
        let toRoot = store.parentRenaming[Int(start)]           // start → root
        return RenamedId(ClassID(root), rid.renaming.compose(toRoot.inverse()))
    }

    /// Resolve `rid` to its root WITH compression. Identical to `findReadOnly`; kept as a
    /// `mutating` entry point for call-site clarity (merges/the matcher).
    @inlinable public mutating func find(_ rid: RenamedId) -> RenamedId {
        findReadOnly(rid)
    }

    /// Assert `a` and `b` (invoked in a shared context) are equal. Returns
    /// the survivor/loser class ids and the witness (loser-slots →
    /// survivor-slots), or nil if already equal.
    @discardableResult
    @inlinable public mutating func union(
        _ a: RenamedId, _ b: RenamedId
    ) -> (survivor: ClassID, loser: ClassID, witness: Renaming)? {
        let ra = findReadOnly(a)                   // (rootA, rrA) — benign compression
        let rb = findReadOnly(b)                   // (rootB, rrB)
        if ra.classID == rb.classID { return nil }

        // Witness rootA-slots → rootB-slots = rrB⁻¹ ∘ rrA. Survivor = rootB (UNCHANGED
        // direction — keeps the matcher's convergence undisturbed).
        let w = rb.renaming.inverse().compose(ra.renaming)
        ensureUnique()                             // STRUCTURAL write below → isolate first
        store.parent[Int(ra.classID.rawValue)] = rb.classID.rawValue
        store.parentRenaming[Int(ra.classID.rawValue)] = w
        return (survivor: rb.classID, loser: ra.classID, witness: w)
    }
}
