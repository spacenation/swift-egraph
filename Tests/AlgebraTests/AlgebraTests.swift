// SPDX-License-Identifier: MIT
import Testing
import EGraphDSL
@testable import Algebra

@Suite("Algebra example")
struct AlgebraExampleTests {
    let alg = AlgebraEngine()

    @Test("optimize: strength reduction via cost-based extraction")
    func optimize() throws {
        #expect(try alg.optimize("x * 2") == "x << 1")
        #expect(try alg.optimize("x * 4") == "x << 2")
        #expect(try alg.optimize("x * 8") == "x << 3")
    }

    @Test("simplify: identities + constant folding")
    func simplify() throws {
        #expect(try alg.simplify("x + 0") == "x")
        #expect(try alg.simplify("x * 1") == "x")
        #expect(try alg.simplify("(x + 0) * 1") == "x")
        #expect(try alg.simplify("2 + 3") == "5")
    }

    @Test("solve: isolate x via sound rearrangement + folding")
    func solve() throws {
        #expect(try alg.solve("2 * x + 3 = 7") == "x = 2")
        #expect(try alg.solve("3 * (x - 1) = 9") == "x = 4")
        #expect(try alg.solve("x + 5 = 12") == "x = 7")
    }

    @Test("parse errors are rejected")
    func parseErrors() {
        #expect(throws: AlgebraError.self) { _ = try alg.optimize("2 * * 3") }
        #expect(throws: AlgebraError.self) { _ = try alg.optimize("(x + 1") }
    }

    @Test("string rules are also supported: a rule parsed from text drives the same rewrite")
    func stringRules() throws {
        // The default rules use the typed `ruleSet` builder, but the same rules can be written as strings and
        // parsed at runtime — useful when rules come from a config file rather than source.
        var g = EGraph<Algebra, ConstantFolding, NoSlots>(analysis: ConstantFolding())
        g.enableAnalysisPropagation()
        let root = try g.lowerProgram(Array("x * 2"))
        _ = g.saturate([try g.parseRule("?a * 2 => ?a << 1")])
        #expect(g.render(root) == "x << 1")
    }
}
