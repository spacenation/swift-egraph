// SPDX-License-Identifier: MIT
import Testing
import Lambda

// Phase C — slotted saturation: SlottedRule + matchAllSlotted + instantiate +
// merge + fixpoint, the binder-aware counterpart of the NoSlots Runner.

// Binder-free slotted rule: app(?f, ?x) → ?f  (projection; tests the core
// slotted saturate loop — match metas, instantiate, merge).
@Test func slottedSaturateBinderFree() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let g = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])   // λx.x
    let app = e.add(op: .app, children: [.ref(g), .ref(g)])              // app(g, g)
    let rule = SlottedRule<Lambda>("proj",
        .op(.app, [.meta(MetaVar(0)), .meta(MetaVar(1))]),
        into: .meta(MetaVar(0)))
    e.saturate([rule])
    #expect(e.findReadOnly(app).classID == e.findReadOnly(g).classID)
}

// Rule UNDER a binder, matching a bound-slot occurrence (η-shaped):
//   lam(bind ?s. app(?f, slot ?s)) → ?f
// tests binder matching, slot matching, meta capture, and RHS = meta. (The
// η side-condition "?f doesn't mention ?s" is satisfied here: g is closed.)
@Test func slottedSaturateUnderBinder() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let g = e.add(op: .lam, children: [.bind(Slot(5), .slot(Slot(5)))])  // λy.y (closed)
    let body = e.add(op: .app, children: [.ref(g), .slot(Slot(9))])      // app(g, s)
    let term = e.add(op: .lam, children: [.bind(Slot(9), .ref(body))])   // λs. app(g, s)
    let rule = SlottedRule<Lambda>("eta",
        .op(.lam, [.bind(Slot(0), .op(.app, [.meta(MetaVar(0)), .slot(Slot(0))]))]),
        into: .meta(MetaVar(0)))
    e.saturate([rule])
    #expect(e.findReadOnly(term).classID == e.findReadOnly(g).classID)
}

// A rule set with nothing to do reaches a genuine fixpoint (.saturated).
@Test func slottedSaturateReachesFixpoint() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let g = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])
    _ = e.add(op: .app, children: [.ref(g), .ref(g)])
    // a rule that never matches (no `box` op exists here is impossible —
    // use one whose LHS shape isn't present): match app of a lam-bind, none.
    let rule = SlottedRule<Lambda>("noop",
        .op(.app, [.op(.app, [.meta(MetaVar(0)), .meta(MetaVar(1))]), .meta(MetaVar(2))]),
        into: .meta(MetaVar(0)))
    let reason = e.saturate([rule])
    #expect(reason == .saturated)
}
