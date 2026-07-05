// SPDX-License-Identifier: MIT
//
// CongruenceCheck.swift — a debug invariant for congruence closure.
//
// FUNDAMENTAL invariant of a correct e-graph: no two DISTINCT classes may hold
// congruent nodes (same op + canonical children). `add`'s hashcons + `rebuild`'s
// repair are supposed to maintain it. If they don't, the class partition is
// incomplete — provably-equal terms aren't merged — and, because the gap is
// order-sensitive, it shows up as flakiness under Swift's randomized hashing.
//
// This checker is the diagnostic: run it after `rebuild()`/saturation; a
// non-empty result is a located bug (the exact congruent pair the engine failed
// to merge), not a heisenbug.

extension EGraph {

    /// Every (classA, classB, op) where a node of classA and a node of classB share
    /// a canonical form yet the two classes are distinct — i.e. a congruence the
    /// closure failed to discover. Empty ⇒ the invariant holds.
    public func congruenceViolations() -> [(ClassID, ClassID, L.Op)] {
        var byForm: [ENode<L, S>: ClassID] = [:]
        var out: [(ClassID, ClassID, L.Op)] = []
        for cid in 0..<classNodes.count {
            let root = uf.root(of: ClassID(UInt32(cid)))
            for node in classNodes[cid] {
                let canon = canonicalNode(node)
                if let other = byForm[canon] {
                    let otherRoot = uf.root(of: other)
                    if otherRoot != root { out.append((otherRoot, root, node.op)) }
                } else {
                    byForm[canon] = root
                }
            }
        }
        return out
    }

    /// True iff the congruence invariant holds (no distinct classes share a
    /// congruent node). Cheap to assert in tests after saturation.
    public var congruenceClosed: Bool { congruenceViolations().isEmpty }
}
