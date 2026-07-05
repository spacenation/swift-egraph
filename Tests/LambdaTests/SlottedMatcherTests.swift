// SPDX-License-Identifier: MIT
import Testing
import Lambda

// #1: the general slotted Pattern matcher, on Lambda.
private func m(_ i: UInt32) -> SlottedPattern<Lambda> { .meta(MetaVar(i)) }

// Match a plain application: app(?f, ?x) binds both children.
@Test func slottedMatchApp() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let k = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])  // λx.x
    _ = e.add(op: .app, children: [.ref(k), .ref(k)])                   // (k k)

    let pat = SlottedPattern<Lambda>.op(.app, [m(0), m(1)])
    let matches = e.matchAllSlotted(pat)
    #expect(matches.count == 1)
    #expect(matches.first?.subst[MetaVar(0)] != nil)
    #expect(matches.first?.subst[MetaVar(1)] != nil)
}

// Match the β redex declaratively: app(lam(bind ?s. ?body), ?arg).
@Test func slottedMatchRedex() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let k = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])  // λx.x
    _ = e.add(op: .app, children: [.ref(k), .ref(k)])                   // (λx.x)(λx.x)

    let pat = SlottedPattern<Lambda>.op(.app, [
        .op(.lam, [.bind(Slot(100), m(0))]),   // lam(bind ?s. ?body)
        m(1),                                  // ?arg
    ])
    let matches = e.matchAllSlotted(pat)
    #expect(matches.count == 1)
    #expect(matches.first?.subst[MetaVar(0)] != nil)   // ?body bound
    #expect(matches.first?.subst[MetaVar(1)] != nil)   // ?arg  bound
}

// A pattern that shouldn't match: app where the function isn't a lam.
@Test func slottedMatchNoRedex() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let k = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])
    let app = e.add(op: .app, children: [.ref(k), .ref(k)])
    _ = e.add(op: .app, children: [.ref(app), .ref(k)])   // ((k k) k): function is an app

    // pattern requiring the function to be an app whose function is a lam…
    // here just require the redex shape and count matches: only the inner
    // (k k) is a redex; ((k k) k) is not (its function is an app, not a lam).
    let pat = SlottedPattern<Lambda>.op(.app, [
        .op(.lam, [.bind(Slot(100), m(0))]),
        m(1),
    ])
    let matches = e.matchAllSlotted(pat)
    #expect(matches.count == 1)   // only the inner (k k)
}
