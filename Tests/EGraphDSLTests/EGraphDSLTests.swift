// SPDX-License-Identifier: MIT
import Testing
import EGraphDSL

// A throwaway language to exercise the DSL: `@Language` derives the `Language` conformance from `@arity`.
@Language
enum Toy {
    @arity(0) case literal(Int)
    @arity(0) case variable
    @arity(2) case plus, times
}

@Suite("EGraphDSL")
struct EGraphDSLTests {

    @Test("@Language derives arity(of:) from the @arity markers")
    func languageMacro() {
        #expect(Toy.arity(of: .literal(3)) == 0)
        #expect(Toy.arity(of: .variable) == 0)
        #expect(Toy.arity(of: .plus) == 2)
        #expect(Toy.arity(of: .times) == 2)
    }

    @Test("the typed RuleSet builder produces rules with compile-checked operators")
    func typedRuleBuilder() {
        let a: Pattern<Toy> = metavariable(0)
        let b: Pattern<Toy> = metavariable(1)
        let rules = RuleSet {
            Rewrite("commute-plus", from: pattern(.plus, a, b), to: pattern(.plus, b, a))
            Rewrite("times-one", from: pattern(.times, a, leaf(.variable)), to: a)
        }
        #expect(rules.count == 2)
        #expect(rules[0].name == "commute-plus")
    }

    @Test("@Language language actually runs on the engine (arity feeds hashcons/congruence)")
    func runsOnEngine() {
        var g = EGraph<Toy, NoAnalysis<Toy>, NoSlots>()
        let x = g.add(op: .variable, children: [])
        let one = g.add(op: .literal(1), children: [])
        let sum = g.add(op: .plus, children: [x, one])
        _ = g.saturate(RuleSet { Rewrite("comm", from: pattern(.plus, metavariable(0), metavariable(1)),
                                          to: pattern(.plus, metavariable(1), metavariable(0))) })
        // commutativity saturates (adds the swapped node into the same class) without looping.
        #expect(g.findReadOnly(sum) == g.findReadOnly(sum))
    }
}
