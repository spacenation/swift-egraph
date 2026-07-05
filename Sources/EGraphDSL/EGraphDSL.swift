// SPDX-License-Identifier: MIT
//
// EGraphDSL — the ergonomic layer over the engine: the `@Language` macro (derives the `Language` conformance)
// and a typesafe `RuleSet` result-builder for compile-checked rewrite rules. Importing EGraphDSL also gives you
// the whole engine (re-exported), so a language target depends on this one module.

@_exported import EGraph

// MARK: - macros

/// Derive the `Language` conformance for an operator `enum` from its cases and their `@arity(n)` markers:
///
///     @Language enum Arithmetic {
///         @arity(0) case number(Int)
///         @arity(0) case variable(UInt32)
///         @arity(2) case add, multiply
///     }
///
/// generates `static func arity(of:) -> Int`, so you don't hand-write (and can't get out of sync with) the
/// operator/arity table. It also adds the operator conformances the engine needs — `Hashable`, `Sendable`,
/// `BitwiseCopyable` — so you don't repeat them on the enum. Every case must carry an `@arity`.
@attached(extension, conformances: Language, Hashable, Sendable, BitwiseCopyable, names: arbitrary)
public macro Language() = #externalMacro(module: "EGraphMacros", type: "LanguageMacro")

/// Marks the arity (child count) of an operator case, read by `@Language`. Emits nothing on its own.
@attached(peer)
public macro arity(_ count: Int) = #externalMacro(module: "EGraphMacros", type: "ArityMacro")
