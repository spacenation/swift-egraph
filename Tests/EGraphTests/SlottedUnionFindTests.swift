// SPDX-License-Identifier: MIT
import Testing
import EGraph

// Test-first spec for the renaming-carrying union-find (#7 core).
//
// In the slotted world, classes have slot interfaces and a merge carries
// a RENAMING witness bridging the two interfaces. `find` composes those
// renamings along the path and returns a RenamedId. The invariant that
// makes it correct: two invocations asserted EQUAL resolve to the SAME
// RenamedId afterwards.

// A root returns itself, renaming untouched.
@Test func slottedUFRootIsIdentity() {
    var uf = SlottedUnionFind()
    let a = uf.makeSet(slots: [Slot(0), Slot(1)])
    let r = uf.find(RenamedId(a, Renaming([Slot(0): Slot(3), Slot(1): Slot(4)])))
    #expect(r.classID == a)
    #expect(r.renaming.apply(Slot(0)) == Slot(3))     // unchanged at root
}

// THE core invariant: union two invocations (equal in some context), and
// afterwards both resolve to the identical RenamedId — even when their
// slot interfaces line up in DIFFERENT orders (a swap).
@Test func slottedUFEqualThingsResolveEqually() {
    var uf = SlottedUnionFind()
    let a = uf.makeSet(slots: [Slot(0), Slot(1)])
    let b = uf.makeSet(slots: [Slot(0), Slot(1)])
    // A invoked as {0↦7, 1↦8}; B invoked as {0↦8, 1↦7} — same context,
    // interfaces matched up swapped.
    let aCtx = RenamedId(a, Renaming([Slot(0): Slot(7), Slot(1): Slot(8)]))
    let bCtx = RenamedId(b, Renaming([Slot(0): Slot(8), Slot(1): Slot(7)]))
    uf.union(aCtx, bCtx)
    #expect(uf.find(aCtx) == uf.find(bCtx))           // resolve identically
}

// Self-union is a no-op.
@Test func slottedUFAlreadyEqualNoop() {
    var uf = SlottedUnionFind()
    let a = uf.makeSet(slots: [Slot(0)])
    let ctx = RenamedId(a, Renaming([Slot(0): Slot(2)]))
    uf.union(ctx, ctx)
    #expect(uf.find(ctx).classID == a)
}
