// SPDX-License-Identifier: MIT
//
// MetaVar.swift — a pattern hole.
//
// A `MetaVar` is the `?x` in a rule like `(+ ?x 0) → ?x`. It's a dense
// integer id (same handle discipline as ClassID/NodeID), bound during
// matching to the CLASS found at that position.

@frozen
public struct MetaVar: Hashable, Sendable, BitwiseCopyable {
    public var rawValue: UInt32
    @inlinable public init(_ rawValue: UInt32) { self.rawValue = rawValue }
}
