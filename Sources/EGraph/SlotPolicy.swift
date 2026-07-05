// SPDX-License-Identifier: MIT
//
// SlotPolicy.swift — slots, made optional.
//
// FUNDAMENTAL #10: whether the engine tracks binders is a TYPE PARAMETER.
// Both policies share ONE union-find (SlottedUnionFind); the policy just
// maps between its public `Ref` and the union-find's internal `RenamedId`,
// and says how to canonicalize a node's children.
//
//   NoSlots : Child = Ref = ClassID. Ref ↔ RenamedId(cls, ∅). Interfaces
//             and witnesses are empty → the flat engine, ~zero overhead.
//   Slotted : Child = SlotChild, Ref = RenamedId. Real slot interfaces;
//             canonicalize relabels slots (α-equivalence) and the Ref
//             carries the renaming that invokes the class in context.

public protocol SlotPolicy: Sendable {
    associatedtype Child: Hashable & Sendable
    associatedtype Ref: Hashable & Sendable
    associatedtype Context

    /// Map the public Ref to the union-find's internal handle and back.
    static func toInternal(_ ref: Ref) -> RenamedId
    static func fromInternal(_ rid: RenamedId) -> Ref
    static func classID(of ref: Ref) -> ClassID

    /// Canonicalize a node's children (resolve refs via the union-find;
    /// for slots, relabel). Returns canonical children + the context
    /// needed to build a Ref to the resulting class.
    static func canonicalize(
        _ children: [Child], in uf: borrowing SlottedUnionFind
    ) -> (canonical: [Child], context: Context)

    static func ref(_ cls: ClassID, _ context: Context) -> Ref
    static func classes(in child: Child) -> [ClassID]
    /// The free slots a new class's canonical children expose (its interface).
    static func freeSlots(of children: [Child]) -> [Slot]

    /// The context that invokes a class on its own interface (identity).
    static func identityContext(forSlots slots: [Slot]) -> Context
    /// Translate a node's child slots through a merge witness (loser →
    /// survivor vocabulary) when migrating the loser's nodes.
    static func translate(_ children: [Child], by witness: Renaming) -> [Child]
}

/// The flat policy: a child IS a class id; the slot interface is empty.
public enum NoSlots: SlotPolicy {
    public typealias Child = ClassID
    public typealias Ref = ClassID
    public typealias Context = Void

    @inlinable public static func toInternal(_ ref: ClassID) -> RenamedId {
        RenamedId(ref, Renaming())
    }
    @inlinable public static func fromInternal(_ rid: RenamedId) -> ClassID { rid.classID }
    @inlinable public static func classID(of ref: ClassID) -> ClassID { ref }

    @inlinable public static func canonicalize(
        _ children: [ClassID], in uf: borrowing SlottedUnionFind
    ) -> (canonical: [ClassID], context: Void) {
        var out: [ClassID] = []
        out.reserveCapacity(children.count)
        for c in children { out.append(uf.findReadOnly(RenamedId(c, Renaming())).classID) }
        return (out, ())
    }

    @inlinable public static func ref(_ cls: ClassID, _ context: Void) -> ClassID { cls }
    @inlinable public static func classes(in c: ClassID) -> [ClassID] { [c] }
    @inlinable public static func freeSlots(of children: [ClassID]) -> [Slot] { [] }
    @inlinable public static func identityContext(forSlots slots: [Slot]) -> Void { () }
    @inlinable public static func translate(_ children: [ClassID], by witness: Renaming) -> [ClassID] { children }
}
