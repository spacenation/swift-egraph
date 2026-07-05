// SPDX-License-Identifier: MIT
//
// Renaming.swift — a map between slot vocabularies.
//
// FUNDAMENTAL #11: a renaming is how a class stored in CANONICAL slot-form
// (`$0, $1, …`) gets invoked in some other context. A reference to a class
// carries a renaming mapping the class's canonical slots into the
// referrer's slots. This is the engine of open-term SHARING: the body is
// stored once; each use supplies a different renaming.
//
//   - α-equivalence  = same canonical form (slots relabeled identically).
//   - substitution   = compose a renaming (no term rebuild → sharing kept).
//
// A renaming is an (injective) partial map Slot → Slot. Backed by a
// dictionary so it's `Hashable` (renamings appear inside hashcons keys)
// and equality is content-based, as a map should be.

public struct Renaming: Hashable, Sendable {
    @usableFromInline var map: [Slot: Slot]

    @inlinable public init(_ map: [Slot: Slot] = [:]) { self.map = map }

    /// The renaming that fixes each listed slot.
    @inlinable public static func identity(on slots: some Sequence<Slot>) -> Renaming {
        var m: [Slot: Slot] = [:]
        for s in slots { m[s] = s }
        return Renaming(m)
    }

    /// Image of `s`, or nil if `s` isn't in the domain.
    @inlinable public func apply(_ s: Slot) -> Slot? { map[s] }

    @inlinable public var domain: [Slot] { Array(map.keys) }
    @inlinable public var image:  [Slot] { Array(map.values) }

    /// True when translating by this witness is a no-op: every slot maps to itself (in
    /// particular the empty map of a CLOSED/0-slot class). Lets `merge` skip per-node
    /// translation and swap node arrays by reference (union-by-size).
    @inlinable public var isIdentity: Bool { map.allSatisfy { $0.key == $0.value } }

    /// Composition: `(self.compose(other))(s) == self(other(s))` —
    /// apply `other` first, then `self`. Slots `other` maps outside
    /// `self`'s domain are dropped.
    @inlinable public func compose(_ other: Renaming) -> Renaming {
        var m: [Slot: Slot] = [:]
        m.reserveCapacity(other.map.count)
        for (s, t) in other.map { if let u = map[t] { m[s] = u } }
        return Renaming(m)
    }

    /// Reverse the (assumed injective) mapping: `k → v` becomes `v → k`.
    @inlinable public func inverse() -> Renaming {
        var m: [Slot: Slot] = [:]
        m.reserveCapacity(map.count)
        for (k, v) in map { m[v] = k }
        return Renaming(m)
    }
}
