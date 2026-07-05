// SPDX-License-Identifier: MIT
//
// EGraphMacros — the compiler-plugin implementations behind `@Language` and `@arity`.
// (Declarations live in EGraphDSL; these are the SwiftSyntax expansions.)

import SwiftSyntax
import SwiftSyntaxMacros
import SwiftCompilerPlugin

@main
struct EGraphMacrosPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [LanguageMacro.self, ArityMacro.self]
}

enum MacroError: Error, CustomStringConvertible {
    case message(String)
    var description: String { switch self { case .message(let m): return m } }
}

// MARK: - @arity(n)  — a no-op peer marker read by @Language

public struct ArityMacro: PeerMacro {
    public static func expansion(of node: AttributeSyntax, providingPeersOf declaration: some DeclSyntaxProtocol,
                                 in context: some MacroExpansionContext) throws -> [DeclSyntax] {
        []   // carries the arity for @Language to read; emits nothing itself
    }
}

// MARK: - @Language  — derive the `Language` conformance (arity(of:)) from the enum's cases + @arity markers

public struct LanguageMacro: ExtensionMacro {
    public static func expansion(of node: AttributeSyntax, attachedTo declaration: some DeclGroupSyntax,
                                 providingExtensionsOf type: some TypeSyntaxProtocol,
                                 conformingTo protocols: [TypeSyntax],
                                 in context: some MacroExpansionContext) throws -> [ExtensionDeclSyntax] {
        guard let enumDecl = declaration.as(EnumDeclSyntax.self) else {
            throw MacroError.message("@Language can only be attached to an enum")
        }
        var arms: [String] = []
        for member in enumDecl.memberBlock.members {
            guard let caseDecl = member.decl.as(EnumCaseDeclSyntax.self) else { continue }
            let arity = arityAttribute(caseDecl.attributes)
            guard let arity else {
                throw MacroError.message("every case needs an @arity(n) marker (missing on `\(caseDecl.elements.first?.name.text ?? "?")`)")
            }
            for element in caseDecl.elements {
                arms.append("        case .\(element.name.text): return \(arity)")
            }
        }
        let body = arms.isEmpty ? "        _ = op; return 0" : arms.joined(separator: "\n")
        // Conform to `Language` (with the derived `arity`) AND to the operator constraints the engine needs —
        // `Hashable` (hashconsing), `Sendable` (concurrency), `BitwiseCopyable` (the value store) — which are
        // synthesized for an eligible enum, so the author doesn't have to repeat them.
        let ext = try ExtensionDeclSyntax(
            """
            extension \(type.trimmed): Language, Hashable, Sendable, BitwiseCopyable {
                public static func arity(of op: \(type.trimmed)) -> Int {
                    switch op {
            \(raw: body)
                    }
                }
            }
            """
        )
        return [ext]
    }

    /// Read `@arity(N)` off a case declaration's attributes, returning N.
    private static func arityAttribute(_ attributes: AttributeListSyntax) -> Int? {
        for attr in attributes {
            guard let a = attr.as(AttributeSyntax.self),
                  a.attributeName.trimmedDescription == "arity",
                  let args = a.arguments?.as(LabeledExprListSyntax.self),
                  let first = args.first?.expression.as(IntegerLiteralExprSyntax.self) else { continue }
            return Int(first.literal.text)
        }
        return nil
    }
}
