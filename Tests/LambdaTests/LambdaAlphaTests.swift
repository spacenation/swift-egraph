// SPDX-License-Identifier: MIT
import Testing
import Lambda

// Phase 4 (slotted): α-equivalence + open-term sharing, in the real
// engine — EGraph<Lambda, NoAnalysis, Slotted>. add returns a RenamedId.

// PROOF (α-equivalence): λx.x and λy.y are ONE class — the engine
// canonicalizes their slots identically, so they hashcons together.
@Test func lambdaAlphaEquivalence() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let idX = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])  // λx.x
    let idY = e.add(op: .lam, children: [.bind(Slot(1), .slot(Slot(1)))])  // λy.y
    #expect(idX.classID == idY.classID)                  // same class — α!
}

// PROOF (open-term sharing): λ_.y and λ_.z share the same SHAPE class but
// carry different renamings (which free variable). de Bruijn can't do this.
@Test func lambdaFreeVarSharing() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let ly = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(5)))])  // λx.y
    let lz = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(6)))])  // λx.z
    #expect(ly.classID == lz.classID)                    // same body shape
    #expect(ly.renaming != lz.renaming)                  // different free var
}

// SANITY: a different shape is a different class (λx.x vs application).
@Test func lambdaDistinctShapes() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let idX = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])  // λx.x
    let idK = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(9)))])  // λx.free
    #expect(idX.classID != idK.classID)                  // closed ≠ open
}

// PROOF (#7): slotted MERGE resolves in the engine. Two distinct closed
// classes (interface ∅) merged → find resolves them to one class, through
// the renaming-carrying union-find.
@Test func slottedMergeResolves() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let id  = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])  // λx.x
    let app = e.add(op: .app, children: [.ref(id), .ref(id)])             // (λx.x)(λx.x)

    #expect(e.findReadOnly(id).classID != e.findReadOnly(app).classID)    // distinct
    e.merge(id, app)
    #expect(e.findReadOnly(id).classID == e.findReadOnly(app).classID)    // now one class
}

// ERGONOMIC DSL: named λ-terms, no manual slots. α-equivalence + β still
// work through the readable surface.
@Test func lambdaDSL() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let idX = e.add(.lambda("x", .variable("x")))               // λx.x
    let idY = e.add(.lambda("y", .variable("y")))               // λy.y
    #expect(idX.classID == idY.classID)               // α-equivalence, ergonomically

    // (λf.f)(λz.z) β-normalizes to the identity.
    let app = e.add(.apply(.lambda("f", .variable("f")), .lambda("z", .variable("z"))))
    betaSaturate(&e)
    #expect(e.findReadOnly(app).classID == idX.classID)
}

// PROOF (#8 congruence): a ≡ b  ⇒  f(a) ≡ f(b), for SLOTTED classes —
// congruence propagates through rebuild on the slotted path too.
@Test func slottedCongruence() {
    var e = EGraph<Lambda, NoAnalysis<Lambda>, Slotted>()
    let a = e.add(op: .lam, children: [.bind(Slot(0), .slot(Slot(0)))])  // λx.x   (A)
    let b = e.add(op: .app, children: [.ref(a), .ref(a)])               // (a a)  (B)
    let p = e.add(op: .app, children: [.ref(a), .ref(b)])               // (a b)
    let q = e.add(op: .app, children: [.ref(b), .ref(b)])               // (b b)

    #expect(e.findReadOnly(p).classID != e.findReadOnly(q).classID)     // distinct
    e.merge(a, b)                                                        // assert a ≡ b
    e.rebuild()                                                          // propagate
    #expect(e.findReadOnly(p).classID == e.findReadOnly(q).classID)     // ⇒ (a b) ≡ (b b)
}
