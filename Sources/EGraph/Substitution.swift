// SPDX-License-Identifier: MIT
//
// Substitution.swift — β: substitute a TERM for a variable (#9).
//
// FUNDAMENTAL #14: this is the operation de Bruijn can't do without
// rebuilding the whole term. Slotted substitution rebuilds ONLY the spine
// down to each occurrence of `slot`:
//   - subterms NOT mentioning `slot` stay as `.ref`s (shared, untouched);
//   - subterms that do are "lifted" into the current vocabulary by
//     COMPOSING renamings (not reconstructing) and recursed into.
// Capture is avoided by freshening any binder that would capture a free
// slot of `arg`.

extension SlotChild {
    /// Every slot appearing here (free, bound, and `.ref` renaming images)
    /// — used to pick capture-avoiding fresh slots.
    var allSlots: Set<Slot> {
        switch self {
        case .slot(let s):
            return [s]
        case .bind(let b, let inner):
            return inner.allSlots.union([b])
        case .ref(let rid):
            return Set(rid.renaming.image)
        }
    }
}

extension EGraph where S == Slotted {

    /// Substitute `slot` with `arg` throughout `body`. Sharing-preserving
    /// (only the spine to each occurrence is rebuilt) and capture-avoiding
    /// (binders that would capture `arg`'s free slots are freshened).
    /// Precondition: the referenced terms are acyclic (true for the terms
    /// β operates on, before any cyclic saturation).
    public mutating func substitute(
        _ body: SlotChild, _ slot: Slot, with arg: SlotChild
    ) -> SlotChild {
        var base: UInt32 = 0
        for s in body.allSlots.union(arg.allSlots) { base = max(base, s.rawValue &+ 1) }
        var gen = SlotAllocator(startingAt: base)
        var visited: Set<UInt32> = []
        return substRec(body, slot, with: arg, &gen, &visited)
    }

    /// β-apply: if `binder`'s class is a unary binder `op(bind s. body)`,
    /// return `body[s := arg]` (the reduct). Generic over the binder op —
    /// the "dynamic rule" β uses. Returns nil if the class isn't a unary
    /// binder.
    public mutating func applyBinder(_ binder: RenamedId, to arg: SlotChild) -> SlotChild? {
        let cls = uf.root(of: binder.classID)
        // A class may hold several nodes after merges (e.g. an app that
        // reduced to a λ). Find the binder node — the λ is the normal form.
        var binderNode: ENode<L, S>?
        for n in classNodes[Int(cls.rawValue)] where n.children.count == 1 {
            if case .bind = n.children[0] { binderNode = n; break }
        }
        guard let node = binderNode,
              case .bind(var s, var body) = node.children[0]
        else { return nil }
        // CAPTURE-AVOIDANCE for the BOUND slot. We strip the `.bind` wrapper and lift the
        // bare `body` through `binder.renaming`, so a free slot of `body` (a reference to an
        // OUTER binder) can lift onto a context slot whose value numerically equals the bound
        // `s`. Then `substitute(_, s, …)` would wrongly hit that outer reference — capturing it
        // (e.g. `{a -> {b -> a}(9)}(4)` gave 9 instead of 4: the inner bound `b` and the lifted
        // `a` both became Slot(0)). `translateChild`'s own `.bind` capture-avoidance can't help
        // here because we already removed the `.bind`. So if `s` collides with the renaming's
        // image, α-rename `s` to a fresh slot before lifting.
        let image = Set(binder.renaming.map.values)
        if image.contains(s) {
            var used = image
            used.formUnion(binder.renaming.map.keys)
            for sl in body.allSlots { used.insert(sl) }
            for sl in arg.allSlots { used.insert(sl) }
            var fresh = Slot(s.rawValue &+ 1)
            while used.contains(fresh) { fresh = Slot(fresh.rawValue &+ 1) }
            body = Slotted.translateChild(body, Renaming([s: fresh]))
            s = fresh
        }
        // Lift the body into the caller's context, then substitute the bound slot with arg.
        let liftedBody = Slotted.translateChild(body, binder.renaming)
        return substitute(liftedBody, s, with: arg)
    }

    /// β-normalize to a genuine FIXPOINT (no fuel): reduce every
    /// `app(binder, arg)` redex until none remain. This terminates ONLY if the
    /// caller's rewrite system is strongly normalizing (every term has a normal
    /// form). PRECONDITION: the input is normalizing — do NOT call on a
    /// non-normalizing term such as Ω (`(λx. x x)(λx. x x)`), which would loop
    /// forever; for possibly-diverging input use a bounded reducer/saturation
    /// with a `StopReason` instead.
    ///
    /// `appOp` is the application operator; a redex's function must be a unary
    /// binder (its class node is a single `.bind`). Works for ANY slotted
    /// language with λ/app binders.
    @discardableResult
    public mutating func betaNormalize(appOp: L.Op) -> Bool {
        var any = false
        while true {
            var changed = false
            for appClass in classes(withOp: appOp) {
                guard let node = nodes(of: appClass).first(where: { $0.op == appOp }),
                      node.children.count == 2,
                      case .ref(let funcRef) = node.children[0]
                else { continue }
                guard let result = applyBinder(funcRef, to: node.children[1]),
                      case .ref(let resultRef) = result
                else { continue }
                let appRef = selfReference(appClass)
                if findReadOnly(appRef).classID != findReadOnly(resultRef).classID {
                    merge(appRef, resultRef)
                    changed = true; any = true
                }
            }
            rebuild()
            if !changed { break }
        }
        return any
    }

    /// BOUNDED β-normalization: like `betaNormalize(appOp:)` but capped at `maxRounds` reduction passes, so it
    /// returns a `StopReason` instead of possibly looping forever on a non-normalizing term (e.g. Ω). This is
    /// the safe entry point for a possibly-diverging (untyped) language: `.saturated` means a pass left NO
    /// redex — a genuine β-normal form — while `.iterationLimit` means the cap was reached first.
    @discardableResult
    public mutating func betaNormalize(appOp: L.Op, maxRounds: Int) -> StopReason {
        for _ in 0..<maxRounds {
            var changed = false
            for appClass in classes(withOp: appOp) {
                guard let node = nodes(of: appClass).first(where: { $0.op == appOp }),
                      node.children.count == 2,
                      case .ref(let funcRef) = node.children[0],
                      let result = applyBinder(funcRef, to: node.children[1]),
                      case .ref(let resultRef) = result
                else { continue }
                let appRef = selfReference(appClass)
                if findReadOnly(appRef).classID != findReadOnly(resultRef).classID {
                    merge(appRef, resultRef); changed = true
                }
            }
            rebuild()
            if !changed { return .saturated }
        }
        return .iterationLimit
    }

    /// INCREMENTAL β (seed-compile O(N) fix). The full-scan `betaNormalize` re-examines ALL O(N)
    /// app classes every driver round → O(N²). Here a persistent `cursor` over the `appOp` node-log
    /// processes each app EXACTLY ONCE, plus the app PARENTS of `dirty` classes — a redex appears
    /// only when an app is new or its function just became a binder (a change to the function's class,
    /// whose parent is that app). β-reducing creates new app nodes; the cursor sweeps them next loop.
    @discardableResult
    public mutating func betaNormalize(appOp: L.Op, cursor: inout Int, dirty: Set<ClassID>) -> Bool {
        var any = false
        // Reduce the SPECIFIC app `node` (in class `appCls`) if its function is a binder. Node-granular:
        // never scans `appCls`'s (possibly O(N) accreted) node list.
        func reduce(_ node: ENode<L, S>, _ appCls: ClassID) {
            guard node.op == appOp, node.children.count == 2,
                  case .ref(let funcRef) = node.children[0],
                  let result = applyBinder(funcRef, to: node.children[1]),
                  case .ref(let resultRef) = result else { return }
            let appRef = selfReference(appCls)
            if findReadOnly(appRef).classID != findReadOnly(resultRef).classID { merge(appRef, resultRef); any = true }
        }
        // A redex appears when an app's FUNCTION just became a binder. For each changed class, its parent
        // app NODES (where it sits in function position) are exactly those new redexes — found
        // node-granularly via `parentNodes`, so we never re-scan a big app class. `.first` would be
        // order-sensitive (union-by-size reorders non-representative nodes) and miss the λ application —
        // the higherOrderOverLargeList stall. NEW apps come from the cursor below.
        var seed: [(ENode<L, S>, ClassID)] = []
        for d in dirty { for p in parentNodes(of: d) { seed.append((p.node, p.cls)) } }
        while true {
            let work = seed; seed = []
            var newApps: [ClassID] = []
            let count = opNodeCount(appOp)
            while cursor < count { cursor += 1; if let r = opNodeRoot(appOp, at: cursor - 1) { newApps.append(r) } }
            if work.isEmpty && newApps.isEmpty { break }
            let clBefore = changeLogCount   // re-seed from β's OWN merges
            for (node, cls) in work { reduce(node, uf.root(of: cls)) }
            // NEW app classes are fresh & small (just hashconsed) — the representative IS the new app.
            var seen = Set<ClassID>()
            for ac0 in newApps {
                let ac = uf.root(of: ac0)
                guard seen.insert(ac).inserted else { continue }
                if let node = nodes(of: ac).first(where: { $0.op == appOp }) { reduce(node, ac) }
            }
            rebuild()
            for c in changeLogSlice(from: clBefore) { for p in parentNodes(of: c) { seed.append((p.node, p.cls)) } }
        }
        return any
    }

    /// CONVERSION-CHECKING = normalize, then `eg_find`. Two terms are
    /// definitionally equal iff they land in one class after β-normalization.
    public mutating func convert(_ a: RenamedId, _ b: RenamedId, appOp: L.Op) -> Bool {
        betaNormalize(appOp: appOp)
        return findReadOnly(a).classID == findReadOnly(b).classID
    }

    private mutating func substRec(
        _ body: SlotChild, _ slot: Slot, with arg: SlotChild, _ gen: inout SlotAllocator,
        _ visited: inout Set<UInt32>
    ) -> SlotChild {
        switch body {
        case .slot(let s):
            return s == slot ? arg : .slot(s)

        case .bind(let b, let inner):
            if arg.freeSlots.contains(b) {
                // The binder would capture a free slot of arg → freshen it.
                let fresh = gen.fresh()
                let freshened = Slotted.translateChild(inner, Renaming([b: fresh]))
                return .bind(fresh, substRec(freshened, slot, with: arg, &gen, &visited))
            }
            return .bind(b, substRec(inner, slot, with: arg, &gen, &visited))

        case .ref(let rid):
            // No occurrence of `slot` here → leave the reference shared.
            if !rid.renaming.image.contains(slot) { return .ref(rid) }

            // Occurrence inside this class: lift its representative node's
            // children into the current vocabulary (compose renamings),
            // then substitute, then re-add. Sub-refs not on the spine stay
            // shared.
            let cls = uf.root(of: rid.classID)
            // CYCLE GUARD: a self-referential class (an unsound symbolic-saturation merge of a class
            // with one of its own descendants) would recurse forever here. Break the back-edge by
            // leaving it shared — the coinductive fixpoint, matching convertTypesV's visited-set.
            // `defer`-remove makes this PATH-based (a class reachable on two sibling branches — a
            // legitimate DAG — is still expanded on each), only a true ancestor cycle is cut.
            if visited.contains(cls.rawValue) { return .ref(rid) }
            visited.insert(cls.rawValue)
            defer { visited.remove(cls.rawValue) }
            guard let rep = classNodes[Int(cls.rawValue)].first else { return .ref(rid) }
            var sub: [SlotChild] = []
            sub.reserveCapacity(rep.children.count)
            for c in rep.children {
                let lifted = Slotted.translateChild(c, rid.renaming)
                sub.append(substRec(lifted, slot, with: arg, &gen, &visited))
            }
            return .ref(add(op: rep.op, children: sub))
        }
    }
}
