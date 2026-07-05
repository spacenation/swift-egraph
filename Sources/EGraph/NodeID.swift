// SPDX-License-Identifier: MIT

/// Names a single e-NODE in the node pool (one `(op, children)` record).
/// You rarely touch these directly — they're an internal index into the
/// SoA columns. Classes are the public currency; nodes are storage.
@frozen
public struct NodeID: Hashable, Comparable, Sendable, BitwiseCopyable {
    public var rawValue: UInt32
    
    @inlinable public init(_ rawValue: UInt32) {
        self.rawValue = rawValue
    }
    
    @inlinable public static func < (lhs: NodeID, rhs: NodeID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
