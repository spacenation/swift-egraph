// SPDX-License-Identifier: MIT
import Testing
import Lambda

// AUTOMATIC β: the "dynamic rule" — find every app(binder, arg) redex,
// compute the reduct via `applyBinder`, merge it in, repeat to a fixpoint.
// This is the slotted matcher (targeted redex finder) + dynamic rule
// (computed RHS) + saturation loop, all together.
@discardableResult
func betaSaturate(_ e: inout EGraph<Lambda, NoAnalysis<Lambda>, Slotted>) -> Bool {
    e.betaNormalize(appOp: .app)   // total reduction → genuine fixpoint, no fuel
}

// PROOF (automatic β): (λx.x)((λx.x)(λx.x)) normalizes to λx.x — the
// redexes reduce on their own during saturation.
@Test func betaNormalizes() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let k     = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])  // λx.x
    let inner = e.add(op: .app, children: [.ref(k), .ref(k)])               // (λx.x)(λx.x)
    let outer = e.add(op: .app, children: [.ref(k), .ref(inner)])           // (λx.x)(inner)

    betaSaturate(&e)

    #expect(e.findReadOnly(inner).classID == e.findReadOnly(k).classID)     // inner → λx.x
    #expect(e.findReadOnly(outer).classID == e.findReadOnly(k).classID)     // outer → λx.x
}

// β-reduction via the slotted substitution primitive (#9) — the frontier.

// (λx.x) y → y : substituting the body `.slot(x)` yields the argument.
@Test func betaIdentity() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let arg: SlotChild = .slot(Slot(99))                          // y
    let result = e.substitute(.slot(Slot(7)), Slot(7), with: arg) // x := y in (x)
    #expect(result == arg)
}

// (λx. g x) y → (g y) : substitution descends into the application,
// keeps the reference to g shared, rebuilds only the spine to x.
@Test func betaPropagates() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let g = Slot(50), x = Slot(7), y = Slot(99)
    let gx = e.add(op: .app, children: [.slot(g), .slot(x)])      // (g x)
    let result = e.substitute(.ref(gx), x, with: .slot(y))        // x := y

    let expected = e.add(op: .app, children: [.slot(g), .slot(y)]) // (g y)
    guard case .ref(let rid) = result else { Issue.record("expected .ref"); return }
    #expect(e.findReadOnly(rid).classID == e.findReadOnly(expected).classID)
}

// capture-avoidance: substituting `x := z` under `λz._` freshens the
// binder so the substituted z isn't captured. (λz. x)[x:=z] → λz'. z.
@Test func betaAvoidsCapture() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let x = Slot(7), z = Slot(3)
    let result = e.substitute(.bind(z, .slot(x)), x, with: .slot(z))

    guard case .bind(let b, let inner) = result else { Issue.record("expected .bind"); return }
    #expect(b != z)                 // binder freshened
    #expect(inner == .slot(z))      // substituted z survives, uncaptured
}
