// SPDX-License-Identifier: MIT
import Testing
@testable import Lambda

@Suite("Lambda example")
struct LambdaExampleTests {
    let lam = LambdaEngine()

    @Test("identity normalizes to itself")
    func identity() throws {
        let (t, stop) = try lam.normalize("λx. x")
        #expect(t == "λx. x")
        #expect(stop == .saturated)
    }

    @Test("β-reduction: (λx. x)(λy. y) → λx. x")
    func betaApplyIdentity() throws {
        let (t, stop) = try lam.normalize("(λx. x) (λy. y)")
        #expect(t == "λx. x")
        #expect(stop == .saturated)
    }

    @Test("β-reduction: (λx. λy. x) a b → a is unbound → parse error")
    func unboundIsRejected() {
        #expect(throws: LambdaError.self) { _ = try lam.normalize("λx. y") }
    }

    @Test("α-equivalence is automatic: λx.x ≡ λy.y")
    func alphaEquivalence() throws {
        #expect(try lam.equal("λx. x", "λy. y"))
        #expect(try lam.equal("λf. λx. f x", "λg. λy. g y"))
        #expect(try !lam.equal("λx. x", "λx. λy. x"))
    }

    @Test("const: (λx. λy. x) applied twice keeps the first argument")
    func constFn() throws {
        // (λx. λy. x)(λa. a)(λb. λc. b)  →  λa. a
        let (t, stop) = try lam.normalize("(λx. λy. x) (λa. a) (λb. λc. b)")
        #expect(t == "λx. x")
        #expect(stop == .saturated)
    }

    @Test("Ω self-reproduces → the e-graph recognizes the loop as a FIXPOINT (.saturated)")
    func omegaSaturates() throws {
        // (λx. x x)(λx. x x) β-reduces to ITSELF: the reduct is α-equal to the redex, so it hashcons to the
        // SAME e-class — no new class, no change → the engine reports a genuine fixpoint. Structural sharing
        // tames self-reproduction (like it tames commutativity). It never hangs.
        let (_, stop) = try lam.normalize("(λx. x x) (λx. x x)", maxRounds: 50)
        #expect(stop == .saturated)
    }

    @Test("the round bound engages: too few passes → .iterationLimit; enough → .saturated + result")
    func boundEngages() throws {
        // (λx. x x)(λy. y) needs TWO reduction passes: pass 1 → (λy. y)(λy. y), pass 2 → λy. y. So a cap of
        // 1 stops mid-reduction (.iterationLimit); a larger cap finishes with the normal form. This is how the
        // engine's bounded, never-hanging contract shows up in the example — an honest `StopReason`.
        let capped = try lam.normalize("(λx. x x) (λy. y)", maxRounds: 1)
        #expect(capped.stop == .iterationLimit)
        let full = try lam.normalize("(λx. x x) (λy. y)", maxRounds: 10)
        #expect(full.term == "λx. x")
        #expect(full.stop == .saturated)
    }
}
