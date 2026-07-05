// SPDX-License-Identifier: MIT

// FUNDAMENTAL #1: nothing inside the engine ever holds a pointer to
// another object. Every cross-reference is one of these 32-bit ids.
// That single rule is what makes the whole engine fast:
//   - no pointers between objects  → no ARC retain/release traffic
//   - ids index into flat arrays   → Structure-of-Arrays (SoA) layout
//   - ids are plain integers       → BitwiseCopyable (memcpy, no heap)

/// Names an e-CLASS: an equivalence class of e-nodes the engine treats
/// as equal. This is the id that appears as a *child* of every node —
/// children point at classes, not at other nodes. That single decision
/// is what makes congruence automatic (you'll see it in EGraph.add).
///
/// A `ClassId` is never invalidated. When two classes merge, the loser
/// is *forwarded* to the winner inside the union-find; the loser id keeps
/// working forever and resolves lazily through `find`. So you may store a
/// `ClassId` and trust it across any number of merges.
@frozen
public struct ClassID: Hashable, Comparable, Sendable, BitwiseCopyable {
    public var rawValue: UInt32
    
    @inlinable public init(_ rawValue: UInt32) {
        self.rawValue = rawValue
    }
    
    @inlinable public static func < (lhs: ClassID, rhs: ClassID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
