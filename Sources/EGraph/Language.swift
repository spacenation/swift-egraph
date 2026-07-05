// SPDX-License-Identifier: MIT

// FUNDAMENTAL #2: the engine is generic; the *alphabet* is yours.
// A `Language` answers two questions and nothing more:
//   - what operators exist?            (the `Op` type)
//   - how many children does each take? (`arity`)
//
// That is the entire contract. Reduction rules, optimization rules,
// types, and cost all live ELSEWHERE (as data). The Language is just
// the set of node shapes the engine is allowed to build.

public protocol Language<Op>: Sendable {
    /// The operator discriminant — one value per node "head".
    ///
    /// Must be `BitwiseCopyable` for the SAME reason `ClassId` was:
    /// ops live in a `ContiguousArray<Op>` column, copied by `memcpy`,
    /// no ARC. Must be `Hashable` because the op is half of the
    /// hashcons key `(op, children)`. A `@frozen enum` is the
    /// canonical choice — including enums that carry small immediates
    /// like `.i32Const(Int32)`, which stay `BitwiseCopyable`.
    associatedtype Op: Hashable & Sendable & BitwiseCopyable

    /// How many child e-classes `op` takes. The engine checks this on
    /// `add` and uses it to know how many child slots to read.
    /// `static` because arity is a property of the operator *kind*,
    /// not of any particular e-graph instance.
    static func arity(of op: Op) -> Int
}
