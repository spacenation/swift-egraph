// SPDX-License-Identifier: MIT
//
// A typesafe, compile-checked way to write rewrite rules — the alternative to runtime-parsed rule strings.
// Operator names are checked by the compiler (they must be real cases of your `Language`), and each `pattern`
// application checks its child count against the operator's declared `arity` on construction, so an
// arity mistake is caught immediately rather than misbehaving at saturation time.
//
//     let rules = ruleSet {
//         Rewrite("strength-reduction", pattern(.multiply, a, num(2)), to: pattern(.shift, a, num(1)))
//         Rewrite("add-identity",       pattern(.add, a, num(0)),      to: a)
//     }
//
// where `a = metavariable(0)` etc. Programs stay strings (parsed by each language's own parser); RULES —
// written by the language author in Swift — get compile-time safety here.

import EGraph

/// A single rewrite rule, `from => to`, named for diagnostics. (A thin, self-documenting wrapper over `Rule`.)
public struct Rewrite<L: Language> {
    public let rule: Rule<L>
    public init(_ name: String, from lhs: Pattern<L>, to rhs: Pattern<L>) {
        self.rule = Rule(name, lhs, into: rhs)
    }
}

/// Collects `Rewrite`s into `[Rule<L>]`.
@resultBuilder
public enum RuleSetBuilder<L: Language> {
    public static func buildBlock(_ parts: Rewrite<L>...) -> [Rule<L>] { parts.map(\.rule) }
    public static func buildOptional(_ part: [Rule<L>]?) -> [Rule<L>] { part ?? [] }
    public static func buildEither(first: [Rule<L>]) -> [Rule<L>] { first }
    public static func buildEither(second: [Rule<L>]) -> [Rule<L>] { second }
    public static func buildArray(_ parts: [[Rule<L>]]) -> [Rule<L>] { parts.flatMap { $0 } }
    public static func buildExpression(_ r: Rewrite<L>) -> Rewrite<L> { r }
}

/// A set of rewrite rules, written with the result-builder syntax:
///
///     let rules = RuleSet {
///         Rewrite("strength-reduction", from: multiply(a, number(2)), to: shiftLeft(a, number(1)))
///         Rewrite("add-identity",       from: add(a, number(0)),      to: a)
///     }
///
/// Usable directly as a collection of `Rule<L>` (pass it to `saturate`, iterate it, etc.).
public struct RuleSet<L: Language>: RandomAccessCollection {
    public let rules: [Rule<L>]
    public init(@RuleSetBuilder<L> _ build: () -> [Rule<L>]) { self.rules = build() }

    public var startIndex: Int { rules.startIndex }
    public var endIndex: Int { rules.endIndex }
    public subscript(position: Int) -> Rule<L> { rules[position] }
}

extension EGraph where S == NoSlots {
    /// Saturate with a `RuleSet` (forwards to the array form).
    @discardableResult
    public mutating func saturate(_ ruleSet: RuleSet<L>, iterationLimit: Int = 30,
                                  nodeLimit: Int = 1_000_000) -> StopReason {
        saturate(ruleSet.rules, iterationLimit: iterationLimit, nodeLimit: nodeLimit)
    }
}

/// A pattern that matches an operator applied to `children`. The operator name is compile-checked (it must be
/// a case of `L`); the child count is checked against `L.arity(of: op)` here, so an arity mistake surfaces at
/// rule-construction time, not silently at saturation.
public func pattern<L: Language>(_ op: L.Op, _ children: Pattern<L>...) -> Pattern<L> {
    precondition(children.count == L.arity(of: op),
                 "operator \(op) has arity \(L.arity(of: op)) but was given \(children.count) children")
    return .op(op, children)
}

/// A leaf operator (arity 0), e.g. a constant or nullary case.
public func leaf<L: Language>(_ op: L.Op) -> Pattern<L> {
    precondition(L.arity(of: op) == 0, "leaf(\(op)) used on a non-leaf operator")
    return .op(op, [])
}

/// A pattern metavariable (`?a`), identified by a small integer shared across a rule's two sides.
public func metavariable<L: Language>(_ id: UInt32) -> Pattern<L> { .meta(MetaVar(id)) }
