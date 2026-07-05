// SPDX-License-Identifier: MIT
//
// SlotChild.swift — how a slotted node names its child positions (#3).
//
// `RenamedId` = a class invoked under a renaming. A slotted class is
// stored in canonical slot-form; to reference it you say "that class, with
// its canonical slots mapped into my context like THIS." This is what a
// slotted `add` returns (vs a bare `ClassID` on the flat path).
//
// `SlotChild` mirrors the slotted-e-graph child grammar:
//   - .ref(RenamedId)        invoke a child class under a renaming
//   - .bind(Slot, SlotChild) a binder introducing a slot over its body
//   - .slot(Slot)            a free slot reference
// `indirect` is fine: this is the Slotted-path child type, not flat hot
// storage — and its recursion (binders nesting) is genuine structure.

public struct RenamedId: Hashable, Sendable {
    public var classID: ClassID
    public var renaming: Renaming
    @inlinable public init(_ classID: ClassID, _ renaming: Renaming) {
        self.classID = classID
        self.renaming = renaming
    }
}

public indirect enum SlotChild: Hashable, Sendable {
    case ref(RenamedId)
    case bind(Slot, SlotChild)
    case slot(Slot)
}

extension SlotChild {
    /// The free slots this child contributes to its surrounding node — the
    /// variables visible "from outside." A `.bind` removes the slot it
    /// introduces; a `.ref` exposes its renaming's IMAGE (the context
    /// slots the invocation lands in).
    public var freeSlots: Set<Slot> {
        switch self {
        case .slot(let s):
            return [s]
        case .bind(let bound, let inner):
            return inner.freeSlots.subtracting([bound])
        case .ref(let rid):
            return Set(rid.renaming.image)
        }
    }

    /// The e-classes this child references — used for parent registration
    /// and the op-index (the slotted analogue of `NoSlots.classes`).
    public var classes: [ClassID] {
        switch self {
        case .slot:
            return []
        case .bind(_, let inner):
            return inner.classes
        case .ref(let rid):
            return [rid.classID]
        }
    }
}
