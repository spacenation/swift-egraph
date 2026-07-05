// SPDX-License-Identifier: MIT
import Testing
import EGraph

// Test-first spec for Slot + Renaming (the slotted-e-graph substrate).

// Slots are ordered integer names.
@Test func slotOrderingAndEquality() {
    #expect(Slot(0) < Slot(1))
    #expect(Slot(2) == Slot(2))
}

// The allocator hands out distinct, monotonically fresh slots — a
// principled supply (no magic-number base, ledger rule #5).
@Test func slotAllocatorYieldsFresh() {
    var alloc = SlotAllocator()
    let a = alloc.fresh(), b = alloc.fresh(), c = alloc.fresh()
    #expect(a != b)
    #expect(b != c)
    #expect(a != c)
    #expect(a < b && b < c)            // monotonic
}

// identity(on:) maps each listed slot to itself, nothing else.
@Test func renamingIdentity() {
    let r = Renaming.identity(on: [Slot(0), Slot(1)])
    #expect(r.apply(Slot(0)) == Slot(0))
    #expect(r.apply(Slot(1)) == Slot(1))
    #expect(r.apply(Slot(5)) == nil)   // outside the domain
}

// compose: (f ∘ g)(s) = f(g(s)) — apply g first, then f.
@Test func renamingCompose() {
    let g = Renaming([Slot(0): Slot(1), Slot(1): Slot(2)])   // 0→1, 1→2
    let f = Renaming([Slot(1): Slot(10), Slot(2): Slot(20)]) // 1→10, 2→20
    let fg = f.compose(g)
    #expect(fg.apply(Slot(0)) == Slot(10))                   // 0→1→10
    #expect(fg.apply(Slot(1)) == Slot(20))                   // 1→2→20
}

// inverse: reverse the bijection; involution; r ∘ r⁻¹ = id on image.
@Test func renamingInverse() {
    let r = Renaming([Slot(0): Slot(5), Slot(1): Slot(7)])
    let inv = r.inverse()
    #expect(inv.apply(Slot(5)) == Slot(0))
    #expect(inv.apply(Slot(7)) == Slot(1))
    #expect(r.inverse().inverse() == r)                      // involution

    let id = r.compose(r.inverse())                          // on image {5,7}
    #expect(id.apply(Slot(5)) == Slot(5))
    #expect(id.apply(Slot(7)) == Slot(7))
}
