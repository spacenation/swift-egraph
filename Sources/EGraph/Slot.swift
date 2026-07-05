// SPDX-License-Identifier: MIT
//
// Slot.swift — a variable name in the slotted world.
//
// A `Slot` is an integer name standing for a free (or bound) variable of
// an e-class. Same handle discipline as ClassID: a small `UInt32`,
// `BitwiseCopyable`. The `SlotAllocator` is a principled fresh-name
// supply — a monotonic counter, NOT a magic base (ledger rule #5).

@frozen
public struct Slot: Hashable, Comparable, Sendable, BitwiseCopyable {
    public var rawValue: UInt32
    @inlinable public init(_ rawValue: UInt32) { self.rawValue = rawValue }
    @inlinable public static func < (l: Slot, r: Slot) -> Bool { l.rawValue < r.rawValue }
}

/// Hands out distinct, monotonically increasing slots. Freshness is by
/// construction (a counter that only goes up), not by hoping a large
/// starting offset avoids collisions.
public struct SlotAllocator: Sendable {
    @usableFromInline var next: UInt32
    @inlinable public init(startingAt: UInt32 = 0) { self.next = startingAt }

    @inlinable public mutating func fresh() -> Slot {
        let s = Slot(next)
        next &+= 1
        return s
    }
}
