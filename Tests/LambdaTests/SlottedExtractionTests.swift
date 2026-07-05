// SPDX-License-Identifier: MIT
import Testing
import Lambda

// #2: slotted extraction — pull the normal form out as a term.

// After β-normalizing (λx.x)((λx.x)(λx.x)), extraction yields λx.x.
@Test func slottedExtractNormalForm() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let k     = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])
    let inner = e.add(op: .app, children: [.ref(k), .ref(k)])
    let outer = e.add(op: .app, children: [.ref(k), .ref(inner)])

    betaSaturate(&e)

    let nf = e.extractSlotted(outer)
    let expected = SlotTerm<Lambda>.node(.lam, [.bind(Slot(0), .slot(Slot(0)))])
    #expect(nf == expected)                       // extracted normal form = λx.x
}

// Extraction inlines a non-redex application as a sub-term tree.
@Test func slottedExtractApplication() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let k   = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])  // λx.x
    // (f k) where f is a free variable (slot 9) — not a redex.
    let app = e.add(op: .app, children: [.slot(Slot(9)), .ref(k)])

    let t = e.extractSlotted(app)
    let expected = SlotTerm<Lambda>.node(.app, [
        .slot(Slot(9)),
        .term(.node(.lam, [.bind(Slot(0), .slot(Slot(0)))])),
    ])
    #expect(t == expected)
}
