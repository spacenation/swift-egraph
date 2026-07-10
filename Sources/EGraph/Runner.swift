// SPDX-License-Identifier: MIT
//
// Runner.swift — equality saturation.
//
// FUNDAMENTAL #8: saturation is a loop with a strict READ→WRITE split:
//   1. READ : collect EVERY match of EVERY rule against the current graph
//             (borrowing — cannot mutate; read-then-write phase separation).
//   2. WRITE: instantiate each RHS and merge it with its matched root.
//   3. rebuild() to restore congruence.
//   4. repeat until a fixpoint (nothing new) — or a limit trips.
//
// A reduction rule set reaches `.saturated` (a genuine fixpoint).
// A non-terminating optimization/bloating set trips `.nodeLimit` /
// `.iterationLimit` — the limit is a safety backstop, not the semantics.

public enum StopReason: Sendable, Equatable {
    /// Reached a fixpoint: a full pass produced no new equality and no
    /// new nodes. For a terminating (SN) rule set this is the real answer.
    case saturated
    /// Hit the iteration cap without converging.
    case iterationLimit
    /// The graph grew past the node cap (a bloating/non-terminating set).
    case nodeLimit
}

extension EGraph where S == NoSlots {
    /// Run `rules` to saturation (or a limit). Returns why it stopped.
    @discardableResult
    public mutating func saturate(
        _ rules: [Rule<L>],
        iterationLimit: Int = 30,
        nodeLimit: Int = 1_000_000
    ) -> StopReason {
        for _ in 0..<iterationLimit {
            let startSize = nodeCount

            // READ phase — gather all matches before mutating anything.
            var pending: [(Rule<L>, Match<L>)] = []
            for rule in rules {
                for match in matchAll(rule.lhs) { pending.append((rule, match)) }
            }

            // WRITE phase — apply each match: instantiate RHS, then merge.
            var merged = false
            for (rule, match) in pending {
                guard let rhs = instantiate(rule.rhs, match.subst) else { continue }
                let a = find(match.rootClass)
                let b = find(rhs)
                if a != b { merge(a, b); merged = true }
            }
            rebuild()

            // Fixpoint: a pass that neither merged anything nor grew the
            // graph means the rules have nothing left to say.
            let grew = nodeCount > startSize
            if !merged && !grew { return .saturated }
            if nodeCount > nodeLimit { return .nodeLimit }
        }
        return .iterationLimit
    }
}

extension EGraph where S == Slotted {
    /// Run slotted `rules` to saturation (or a limit) — the binder-aware
    /// counterpart of the NoSlots `saturate`, via `matchAllSlotted`.
    @discardableResult
    public mutating func saturate(
        _ rules: [SlottedRule<L>],
        iterationLimit: Int = 30,
        nodeLimit: Int = 1_000_000
    ) -> StopReason {
        for _ in 0..<iterationLimit {
            let startSize = nodeCount

            // READ — gather all matches before mutating.
            var pending: [(SlottedRule<L>, SlottedMatch<L>)] = []
            for rule in rules {
                for match in matchAllSlotted(rule.lhs) { pending.append((rule, match)) }
            }

            // WRITE — instantiate each RHS, merge with its matched root.
            var merged = false
            for (rule, match) in pending {
                guard let rhs = instantiate(rule.rhs, match.subst),
                      case .ref(let rhsRid) = rhs else { continue }
                let root = selfReference(match.rootClass)
                if find(root).classID != find(rhsRid).classID {
                    merge(root, rhsRid); merged = true
                }
            }
            rebuild()   // incremental congruence repair (fast path). Callers that
                        // need GUARANTEED confluence (proof verification) run
                        // closeCongruence() explicitly afterward.

            let grew = nodeCount > startSize
            if !merged && !grew { return .saturated }
            if nodeCount > nodeLimit { return .nodeLimit }
        }
        return .iterationLimit
    }

    /// COMPLETE saturation with a fast per-pass HEAD→CLASSES index. Semantically equal to
    /// running `matchAllSlotted` for every rule each pass (so it is complete and converges —
    /// the reference behaviour), but instead of scanning EVERY app class for EVERY rule it
    /// builds, once per pass, a map from each app-spine head funref to the classes that carry
    /// it (via a COMPLETE spine DFS — all nodes, all levels), then matches each rule only at
    /// its own head's classes. `matchPatternAt` succeeds at a class only if that class's
    /// spine reaches the rule's head, so head-filtering finds exactly the same matches as
    /// `matchAllSlotted` — no second, divergent incremental matcher, no completeness sweep.
    @discardableResult
    public mutating func saturateComplete(
        _ rules: [SlottedRule<L>], appOp: L.Op, funrefKey: (L.Op) -> Int?,
        iterationLimit: Int = 1_000_000, nodeLimit: Int = 8_000_000,
        seed: Set<ClassID>? = nil, verifyWithFullScan: Bool = true
    ) -> StopReason {
        func patHead(_ p: SlottedPattern<L>) -> Int? {
            var cur = p
            while case .op(let op, let kids) = cur {
                if let k = funrefKey(op) { return k }
                guard op == appOp, let h = kids.first else { return nil }
                cur = h
            }
            return nil
        }
        var rulesByHead: [Int: [SlottedRule<L>]] = [:]
        var headless: [SlottedRule<L>] = []
        for r in rules {
            if case .op(appOp, _) = r.lhs, let h = patHead(r.lhs) { rulesByHead[h, default: []].append(r) }
            else { headless.append(r) }
        }
        // EVERY head symbol reachable through `cls`'s app-spine, exploring ALL nodes at EVERY level
        // (bounded DFS) so head detection agrees with `matchPatternAt`'s backtracking. Big
        // VALUE classes (a large folded constant with thousands of equivalent nodes) carry no rule head
        // worth a full scan — guard them to their first node so value-heavy graphs stay cheap.
        func classHeads(_ cls: ClassID, _ out: inout Set<Int>) {
            var seen = Set<ClassID>()
            var stack: [ClassID] = [uf.root(of: cls)]
            while let c = stack.popLast() {
                guard seen.insert(c).inserted else { continue }
                let ns = classNodes[Int(c.rawValue)]
                // The "scan only the first node" guard keeps value-heavy graphs cheap, but it
                // must apply ONLY to genuine packed-VALUE classes (a big folded constant has thousands
                // of equivalent value-view nodes, none carrying a rule head). A merged
                // FUNCTION-APPLICATION class (a redex whose result merged with equal computations) ALSO
                // exceeds the count; truncating it to one node would hide its head symbol so its rule
                // never fires — a scale-emergent premature fixpoint. A packed-value class holds a
                // childless non-head leaf (a literal/constant); only those are truncated
                // (early-exit `contains`). Function/app classes are always scanned in full.
                // Value-heavy guard, sharpened: a packed-value class (childless non-head leaf)
                // caps how many APP spines are descended — but never to zero. Truncating to the
                // FIRST NODE hid rule heads whenever a nullary RESULT con (.none/.true/...)
                // accreted the app nodes of every call that reduced to it — later matches
                // depending on that class then stalled at a premature fixpoint.
                let appBudget0: Int
                if ns.count > 32, ns.contains(where: { $0.children.isEmpty && funrefKey($0.op) == nil && $0.op != appOp }) {
                    appBudget0 = 32
                } else {
                    appBudget0 = ns.count
                }
                var appBudget = appBudget0
                for n in ns {
                    if let k = funrefKey(n.op) { out.insert(k) }
                    else if n.op == appOp, appBudget > 0, case .ref(let f) = n.children.first {
                        appBudget -= 1
                        stack.append(uf.root(of: f.classID))
                    }
                }
            }
        }
        // INCREMENTAL saturation. Re-scanning EVERY app class each pass makes a sequential
        // reduction chain O(N²): a reduced redex (e.g. an already-rewritten `append` node) stays
        // in its merged class and is re-matched, fruitlessly, every pass. Instead match only an
        // ACTIVE set of classes — seeded each pass by the redexes that could newly fire: the
        // classes of nodes CREATED this pass, plus the PARENTS of classes that MERGED (a child's
        // change can enable a parent's match; cascades up via subsequent merges; `parentRoots`).
        // A new match becomes possible ONLY via a new node or a changed child, so this is
        // complete — but as a SAFETY NET, when the incremental loop reports "done" we run ONE
        // full scan; if it finds a merge the incremental pass missed, we resume from there.
        // (Headless rules — no funref head — are matched in the full scan only.)
        // SEED: start from the classes the caller knows changed (the normalize loop's fold/materialize
        // merges) instead of a full scan → first pass O(seed), not O(graph). With the change-log on,
        // each pass also drains it AFTER rebuild to fold CONGRUENCE-repair merges into the frontier —
        // the matches the full-scan verify used to catch — so with `verifyWithFullScan == false` the
        // incremental is complete on its own and the O(graph) verify is skipped. Turns the O(N) outer
        // rounds from O(N·graph) into O(N·changed).
        var active: Set<ClassID>? = seed         // nil ⇒ scan ALL app classes (first pass / verify)
        let logCongruence = changeLogOn
        for _ in 0..<iterationLimit {
            let startSize = nodeCount
            let logBefore = logCongruence ? changeLogCount : 0   // this pass's merges = slice from here
            let appArr = nodesByOp[appOp] ?? []
            let appCountBefore = appArr.count
            // classes to match this pass
            var headToClasses: [Int: [ClassID]] = [:]
            var seenClass = Set<ClassID>()
            func consider(_ c0: ClassID) {
                let c = uf.root(of: c0)
                guard seenClass.insert(c).inserted else { return }
                var hs = Set<Int>(); classHeads(c, &hs)
                for h in hs where rulesByHead[h] != nil { headToClasses[h, default: []].append(c) }
            }
            let fullScan = (active == nil)
            if let act = active { for c in act { consider(c) } }
            else { for raw in appArr { consider(raw) } }
            var pending: [(SlottedRule<L>, SlottedMatch<L>)] = []
            // DETERMINISM: iterate heads in SORTED order (see history) so the merge/add order —
            // hence future class-ids, hence the normal form — is reproducible across hash seeds.
            for h in headToClasses.keys.sorted() {
                guard let rs = rulesByHead[h], let cs = headToClasses[h] else { continue }
                for c in cs { for r in rs { for m in matchPatternAt(r.lhs, c) { pending.append((r, m)) } } }
            }
            if fullScan { for r in headless { for m in matchAllSlotted(r.lhs) { pending.append((r, m)) } } }
            var merged = false
            var changed: [ClassID] = []
            for (rule, match) in pending {
                guard let rhs = instantiate(rule.rhs, match.subst), case .ref(let rr) = rhs else { continue }
                let root = selfReference(match.rootClass)
                if find(root).classID != find(rr).classID { merge(root, rr); merged = true; if !logCongruence { changed.append(find(root).classID) } }
            }
            rebuild()
            // With the change-log on, this pass's slice captures BOTH the rule merges above AND the
            // congruence merges inside rebuild() — using it for the frontier closes the gap the verify
            // covered, so verify can be skipped. (Append-only: we read, never clear — the outer loop
            // still sees the whole round.)
            let frontier: [ClassID] = logCongruence ? changeLogSlice(from: logBefore) : changed
            if logCongruence { merged = !frontier.isEmpty }
            let grew = nodeCount > startSize
            if !merged && !grew {
                // Converged. A full-scan pass ⇒ true fixpoint. A seeded pass the caller vouched
                // complete (`!verifyWithFullScan`) ⇒ trust it. Else one FULL scan to verify.
                if fullScan || !verifyWithFullScan { return .saturated }
                active = nil
                continue
            }
            if nodeCount > nodeLimit { return .nodeLimit }
            // Seed the next active set: roots of new app nodes + parents of frontier classes.
            var next = Set<ClassID>()
            let appArr2 = nodesByOp[appOp] ?? []
            var i = appCountBefore
            while i < appArr2.count { next.insert(uf.root(of: appArr2[i])); i += 1 }
            for c in frontier {
                let r = uf.root(of: c)
                next.insert(r)
                for p in parentRoots(of: r) { next.insert(p) }
            }
            active = next
        }
        return .iterationLimit
    }

    /// NODE-GRANULAR fast saturation — the O(N) inner engine. Works on a worklist of specific
    /// (node, class) pairs (the consumer nodes a change touched, from `_dirtyNodes`, plus new app
    /// nodes), matching ONLY those nodes — never re-scanning the O(N) equal nodes a recursion-driver
    /// class accretes. Each dirty node is SPINE-EXPANDED (a multi-arg rule matches at the OUTERMOST
    /// `app(app(f,x),y)`, while the recorded consumer is the innermost `app(f,x)`), with per-pass
    /// dedup BY NODE so the same outer app is matched once, not O(fan-in) times. NOT complete on its
    /// own — the caller runs a `saturateComplete` verify round as the backstop. Reads/clears
    /// `_dirtyNodes` (the caller seeds it). Requires `enableDirty()`.
    @discardableResult
    public mutating func saturateNodeGranular(
        _ rules: [SlottedRule<L>], appOp: L.Op, funrefKey: (L.Op) -> Int?,
        iterationLimit: Int = 4_000_000, nodeLimit: Int = 8_000_000
    ) -> StopReason {
        func patHead(_ p: SlottedPattern<L>) -> Int? {
            var cur = p
            while case .op(let op, let kids) = cur {
                if let k = funrefKey(op) { return k }
                guard op == appOp, let h = kids.first else { return nil }
                cur = h
            }
            return nil
        }
        var rulesByHead: [Int: [SlottedRule<L>]] = [:]
        for r in rules { if case .op(appOp, _) = r.lhs, let h = patHead(r.lhs) { rulesByHead[h, default: []].append(r) } }
        func headsOf(_ c0: ClassID, _ depth: Int, _ seen: inout Set<ClassID>) -> Set<Int> {
            let c = uf.root(of: c0)
            if depth > 96 || !seen.insert(c).inserted { return [] }
            let ns = classNodes[Int(c.rawValue)]
            // Same sharpened guard as classHeads: cap app descents on value-heavy classes,
            // never truncate to a single (possibly head-less) node.
            var appBudget: Int
            if ns.count > 32, ns.contains(where: { $0.children.isEmpty && funrefKey($0.op) == nil && $0.op != appOp }) {
                appBudget = 32
            } else {
                appBudget = ns.count
            }
            var out = Set<Int>()
            for n in ns {
                if let k = funrefKey(n.op) { out.insert(k) }
                else if n.op == appOp, appBudget > 0, case .ref(let f) = n.children.first {
                    appBudget -= 1
                    out.formUnion(headsOf(f.classID, depth + 1, &seen))
                }
            }
            return out
        }
        func nodeHeads(_ node: ENode<L, S>) -> Set<Int> {
            if let k = funrefKey(node.op) { return [k] }
            if node.op == appOp, case .ref(let f) = node.children.first { var seen = Set<ClassID>(); return headsOf(f.classID, 0, &seen) }
            return []
        }
        // dirty node `app(f,x)` is the INNERMOST spine app; a multi-arg rule matches at the OUTERMOST.
        // Walk UP the apps where this node's class is the HEAD (first child).
        func spineExpand(_ node: ENode<L, S>, _ cls0: ClassID, _ out: inout [(ENode<L, S>, ClassID)], _ depth: Int, _ vis: inout Set<ClassID>) {
            let cls = uf.root(of: cls0)
            out.append((node, cls))
            if depth > 64 || !vis.insert(cls).inserted { return }
            for p in classParents[Int(cls.rawValue)] {
                guard p.node.op == appOp, let first = p.node.children.first,
                      S.classes(in: first).contains(where: { uf.root(of: $0) == cls }) else { continue }
                spineExpand(p.node, uf.root(of: p.cls), &out, depth + 1, &vis)
            }
        }
        var active: [(node: ENode<L, S>, cls: ClassID)] = _dirtyNodes + _addedNodes
        resetDirty()
        for _ in 0..<iterationLimit {
            if active.isEmpty { return .saturated }
            var pending: [(SlottedRule<L>, SlottedMatch<L>)] = []
            var seenNode = Set<ENode<L, S>>()                 // dedup spine apps BY NODE this pass
            for (node0, cls0) in active {
                var spine: [(ENode<L, S>, ClassID)] = []
                var vis = Set<ClassID>()
                spineExpand(node0, cls0, &spine, 0, &vis)
                for (node, cls) in spine {
                    guard seenNode.insert(node).inserted else { continue }
                    for h in nodeHeads(node).sorted() where rulesByHead[h] != nil {
                        for r in rulesByHead[h]! { if let m = matchPatternAtNode(r.lhs, node, cls) { pending.append((r, m)) } }
                    }
                }
            }
            for (rule, match) in pending {
                guard let rhs = instantiate(rule.rhs, match.subst), case .ref(let rr) = rhs else { continue }
                let root = selfReference(match.rootClass)
                if find(root).classID != find(rr).classID { merge(root, rr) }    // appends to _dirtyNodes
            }
            rebuild()                                                            // congruence merges append too
            if nodeCount > nodeLimit { return .nodeLimit }
            // next worklist: this pass's dirty CONSUMER nodes + the SPECIFIC nodes instantiate created.
            // Both are exact nodes (O(touched)), never a full classNodes scan of a big accreted class.
            var next: [(node: ENode<L, S>, cls: ClassID)] = []
            for d in _dirtyNodes { next.append((d.node, uf.root(of: d.cls))) }
            for d in _addedNodes { next.append((d.node, uf.root(of: d.cls))) }
            resetDirty()
            active = next
        }
        return .iterationLimit
    }

}
