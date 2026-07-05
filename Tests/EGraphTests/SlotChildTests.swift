// SPDX-License-Identifier: MIT
import Testing
import EGraph

// Test-first spec for RenamedId + SlotChild (#3).

// A RenamedId is "this class, invoked under this renaming." Two
// invocations of the same class under DIFFERENT renamings are distinct.
@Test func renamedIdEquality() {
    let a = RenamedId(ClassID(0), Renaming([Slot(0): Slot(3)]))
    let b = RenamedId(ClassID(0), Renaming([Slot(0): Slot(3)]))
    let c = RenamedId(ClassID(0), Renaming([Slot(0): Slot(4)]))
    #expect(a == b)
    #expect(a != c)                                  // different renaming
}

// Free slots = the slots a child exposes to its surrounding node.
@Test func slotChildFreeSlots() {
    // a bare slot is free
    #expect(SlotChild.slot(Slot(2)).freeSlots == [Slot(2)])
    // a binder removes the slot it introduces
    #expect(SlotChild.bind(Slot(0), .slot(Slot(0))).freeSlots == [])
    // but leaves other slots free
    #expect(SlotChild.bind(Slot(0), .slot(Slot(9))).freeSlots == [Slot(9)])
    // a ref exposes its renaming's IMAGE (the context slots it maps into)
    let r = RenamedId(ClassID(5), Renaming([Slot(0): Slot(7), Slot(1): Slot(8)]))
    #expect(SlotChild.ref(r).freeSlots == [Slot(7), Slot(8)])
}

// classes = the e-classes a child references (for parent-registration).
@Test func slotChildClasses() {
    #expect(SlotChild.slot(Slot(0)).classes.isEmpty)
    let r = RenamedId(ClassID(5), Renaming())
    #expect(SlotChild.ref(r).classes == [ClassID(5)])
    #expect(SlotChild.bind(Slot(0), .ref(r)).classes == [ClassID(5)])
}
