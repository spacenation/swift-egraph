// SPDX-License-Identifier: MIT
import Testing
import EGraph

// Test-first spec for slot canonicalization (#5) — the α-equivalence
// core, proven in isolation before it's wired into the engine.
//
// canonicalize(children) relabels every slot to canonical DFS order
// ($0, $1, …) and returns the renaming mapping canonical FREE slots back
// to their original context slots.

// α-EQUIVALENCE: λx.x and λy.y canonicalize identically.
@Test func alphaEquivalenceCanonical() {
    let lamX = SlotChild.bind(Slot(100), .slot(Slot(100)))   // λx.x
    let lamY = SlotChild.bind(Slot(200), .slot(Slot(200)))   // λy.y
    let (cx, _) = Slotted.canonicalize([lamX])
    let (cy, _) = Slotted.canonicalize([lamY])
    #expect(cx == cy)                          // same canonical form
}

// FREE VARIABLES: same shape, renaming records WHICH variable.
@Test func freeVarSharesShapeDiffersRenaming() {
    let (cy, ry) = Slotted.canonicalize([.slot(Slot(7))])
    let (cz, rz) = Slotted.canonicalize([.slot(Slot(9))])
    #expect(cy == cz)                          // identical shape ($0)
    #expect(ry != rz)                          // different invocation
    #expect(ry.apply(Slot(0)) == Slot(7))      // canonical $0 ↦ y
    #expect(rz.apply(Slot(0)) == Slot(9))      // canonical $0 ↦ z
}

// BOUND SLOTS don't escape; FREE slots do.
@Test func boundDoesNotEscape() {
    // λx.x — closed, no free slots → empty renaming
    let (_, r) = Slotted.canonicalize([.bind(Slot(5), .slot(Slot(5)))])
    #expect(r.domain.isEmpty)

    // λx.y — y is free → one free slot; bound x got $0, free y got $1
    let (_, r2) = Slotted.canonicalize([.bind(Slot(5), .slot(Slot(8)))])
    #expect(r2.domain.count == 1)
    #expect(r2.apply(Slot(1)) == Slot(8))
}
