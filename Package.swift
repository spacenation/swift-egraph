// swift-tools-version: 6.3
//
// EGraph — a generic slotted e-graph engine in Swift.
//
// `EGraph<L: Language, A: Analysis, S: SlotPolicy>` is the reusable core: hashcons + union-find +
// congruence closure, optional semilattice Analysis, equality saturation (bounded via `StopReason`),
// slotted α-equivalence for binders, and cost-based extraction. It has NO dependencies.
//
// `EGraphDSL` is the ergonomic layer (depends on swift-syntax): the `@Language` macro (derives the `Language`
// conformance) and a typesafe `RuleSet` result-builder for compile-checked rewrite rules.
//
// Each example language is its OWN target so importing one does not pull the others:
//   • Lambda  — untyped λ-calculus (slotted): α-equivalence for free, capture-avoiding β.
//   • Algebra — expression optimizer + linear-equation solver (non-slotted): Analysis + cost extraction.
//   • ARM64   — Apple-Silicon assembly superoptimizer (non-slotted): strength reduction + instruction selection.
//   • Logic   — boolean-logic minimizer (non-slotted): cost = gate count.

import PackageDescription
import CompilerPluginSupport

let package = Package(
    name: "EGraph",
    platforms: [.macOS(.v10_15)],   // the floor swift-syntax's macro products require; the engine itself is pure
    products: [
        .library(name: "EGraph", targets: ["EGraph"]),
        .library(name: "EGraphDSL", targets: ["EGraphDSL"]),
        .library(name: "Lambda", targets: ["Lambda"]),
        .library(name: "Algebra", targets: ["Algebra"]),
        .library(name: "ARM64", targets: ["ARM64"]),
        .library(name: "Logic", targets: ["Logic"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "600.0.0" ..< "999.0.0"),
    ],
    targets: [
        // The engine — no dependencies.
        .target(name: "EGraph"),
        .testTarget(name: "EGraphTests", dependencies: ["EGraph"]),

        // The ergonomic DSL: `@Language` / `#rule` macros + the `RuleSet` builder.
        .macro(name: "EGraphMacros", dependencies: [
            .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
            .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
        ]),
        .target(name: "EGraphDSL", dependencies: ["EGraph", "EGraphMacros"]),
        .testTarget(name: "EGraphDSLTests", dependencies: [
            "EGraphDSL",
            .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
        ]),

        // Each example language is a standalone target (under Examples/) + its own tests.
        .target(name: "Lambda", dependencies: ["EGraphDSL"], path: "Examples/Lambda"),
        .testTarget(name: "LambdaTests", dependencies: ["Lambda"]),
        .target(name: "Algebra", dependencies: ["EGraphDSL"], path: "Examples/Algebra"),
        .testTarget(name: "AlgebraTests", dependencies: ["Algebra"]),
        .target(name: "ARM64", dependencies: ["EGraphDSL"], path: "Examples/ARM64"),
        .testTarget(name: "ARM64Tests", dependencies: ["ARM64"]),
        .target(name: "Logic", dependencies: ["EGraphDSL"], path: "Examples/Logic"),
        .testTarget(name: "LogicTests", dependencies: ["Logic"]),
    ],
    swiftLanguageModes: [.v6]
)
