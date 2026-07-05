// SPDX-License-Identifier: MIT
//
// Analysis.swift — computed facts per e-class.
//
// FUNDAMENTAL #4: besides "what nodes exist" (Language) and "what's
// equal" (UnionFind), the engine carries one FACT per class, computed
// automatically as the graph grows. TYPES live here. COST lives here.
// Constant values live here. One mechanism, many uses.
//
// An analysis is a SEMILATTICE:
//   - make:  compute a class's fact from a node's op + its children's
//            facts (bottom-up, when a node is added).
//   - join:  combine two facts when their classes MERGE. Must be
//            MONOTONE (merging only moves "up" the lattice) — that's
//            what guarantees the analysis converges during saturation.

/// Did a `join` change the surviving fact? The engine uses this to
/// decide whether a class's PARENTS need re-evaluation after a merge.
public enum DidChange: Sendable { case changed, unchanged }

public protocol Analysis<L>: Sendable {
    associatedtype L: Language

    /// The fact attached to each e-class. `Equatable` so the engine can
    /// detect when `make`/`join` produced something new.
    associatedtype Data: Equatable & Sendable

    /// Compute a freshly-added node's class fact, bottom-up, from the
    /// node's operator and the facts of its children's classes.
    func make(op: L.Op, children: [Data]) -> Data

    /// Richer `make` that also sees the child CLASSES (not just their
    /// facts) — this is what enables TYPES-AS-CLASSES: a term's type can
    /// *be* one of its child classes (e.g. `the(T, v) : T`). Defaults to
    /// ignoring the classes, so existing analyses are unaffected.
    func make(op: L.Op, children: [Data], classes: [ClassID]) -> Data

    /// Merge two classes' facts when the classes union. Mutates `into`
    /// to the joined value; returns whether it changed.
    mutating func join(_ into: inout Data, _ other: Data) -> DidChange
}

extension Analysis {
    public func make(op: L.Op, children: [Data], classes: [ClassID]) -> Data {
        make(op: op, children: children)
    }
}

// MARK: - The "no facts" analysis

/// A zero-sized value. `MemoryLayout<Empty>.size == 0`, so a column of
/// these costs nothing and the compiler erases it under specialization.
/// (This same trick is how we'll make SLOTS optional later.)
@frozen
public struct Empty: Hashable, Sendable, BitwiseCopyable {
    @inlinable public init() {}
}

/// No analysis: the e-graph degrades to a pure equality engine with zero
/// overhead — `Data` is zero-sized, every call inlines to a no-op.
public struct NoAnalysis<L: Language>: Analysis {
    public typealias Data = Empty
    @inlinable public init() {}
    @inlinable public func make(op: L.Op, children: [Empty]) -> Empty { Empty() }
    @inlinable public mutating func join(_ into: inout Empty, _ other: Empty) -> DidChange { .unchanged }
}
