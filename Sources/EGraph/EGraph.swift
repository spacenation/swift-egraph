// SPDX-License-Identifier: MIT
//
// EGraph.swift — the core, generic over the slot policy `S`.
//
// FUNDAMENTAL #5: an e-graph is hashcons (memo) + union-find + congruence
// repair. Children are CLASS refs, so congruent compounds collide in the
// hashcons automatically.
//
// One `SlottedUnionFind` serves both policies (NoSlots uses empty
// renamings). `add`/`find`/`merge` speak the policy's `Ref` (ClassID for
// NoSlots, RenamedId for Slotted); the union-find speaks `RenamedId`, and
// the policy maps between them.
//
// Congruence repair (rebuild) currently lives on the NoSlots path; slotted
// congruence propagation + extraction come with the slotted matcher (#8).

// MARK: - ENode

public struct ENode<L: Language, S: SlotPolicy>: Hashable, Sendable {
    public var op: L.Op
    public var children: [S.Child]
    @inlinable public init(op: L.Op, children: [S.Child]) {
        self.op = op
        self.children = children
    }
}

// MARK: - Parent record

@usableFromInline
struct Parent<L: Language, S: SlotPolicy> {
    @usableFromInline var node: ENode<L, S>
    @usableFromInline var cls: ClassID
    @inlinable init(node: ENode<L, S>, cls: ClassID) {
        self.node = node
        self.cls = cls
    }
}

// MARK: - EGraph

public struct EGraph<L: Language, A: Analysis, S: SlotPolicy> where A.L == L {

    @usableFromInline var analysis: A
    @usableFromInline var uf = SlottedUnionFind()

    @usableFromInline var classNodes:   ContiguousArray<ContiguousArray<ENode<L, S>>> = []
    @usableFromInline var classParents: ContiguousArray<ContiguousArray<Parent<L, S>>> = []
    @usableFromInline var classData:    ContiguousArray<A.Data> = []
    @usableFromInline var memo: [ENode<L, S>: ClassID] = [:]
    @usableFromInline var nodesByOp: [L.Op: ContiguousArray<ClassID>] = [:]
    @usableFromInline var worklist: ContiguousArray<ClassID> = []
    /// APPEND-ONLY log of merge survivors (when enabled), INCLUDING congruence-repair merges
    /// (repair→merge). Append-only with cursors so multiple consumers read their own slice WITHOUT
    /// clearing each other: `saturateComplete` reads this-pass merges (rule + congruence) for its
    /// incremental frontier (complete without a full-scan verify); the normalize loop reads the whole
    /// round to seed the next saturation and to tell materialize which args just became values.
    /// (Possible duplicate survivors — dedup on read.)
    @usableFromInline var _changeLog: [ClassID] = []
    @usableFromInline var changeLogOn: Bool = false
    /// NODE-GRANULAR dirty log: the specific CONSUMER NODES of a changed class (its parent nodes) —
    /// the only nodes whose match can newly fire. Re-matching just these (+ their spine ancestors),
    /// not the whole consumer class (which accretes O(N) equal nodes), is what makes normalize O(N).
    @usableFromInline var _dirtyNodes: [(node: ENode<L, S>, cls: ClassID)] = []
    /// Specific NEW nodes created since last drain (when `dirtyOn`). The node-granular engine matches
    /// THESE (not `classNodes[someClass]`, which is O(N) when the new node lands in a big accreted
    /// class) so a fresh redex is matched in O(1).
    @usableFromInline var _addedNodes: [(node: ENode<L, S>, cls: ClassID)] = []
    @usableFromInline var dirtyOn: Bool = false
    public var mergeCounter = 0          // total successful unions — a round "did work" iff this grew
    /// When ON, the worklist drain ALSO propagates the Analysis UPWARD: after a class's fact changes,
    /// its PARENTS are re-`make`d (their fact may now be computable from the resolved child) and, if
    /// changed, re-queued. This is what turns the value-Analysis into a one-additive-pass / incremental
    /// evaluator — fold/materialize become "the value is just data in `classData`", computed bottom-up
    /// and propagated O(touched). OFF (default) ⇒ zero cost; `NoAnalysis` never needs it.
    @usableFromInline var analysisOn: Bool = false
    /// Classes whose Analysis fact changed during propagation — a frontier a language pass can drain
    /// (e.g. to materialize a folded value as a node) without re-scanning the graph.
    @usableFromInline var _factChanged: [ClassID] = []
    public mutating func enableAnalysisPropagation() { analysisOn = true }
    public var analysisEnabled: Bool { analysisOn }
    public mutating func mutateAnalysis(_ f: (inout A) -> Void) { f(&analysis) }
    public func fact(of cls: ClassID) -> A.Data { classData[Int(uf.root(of: cls).rawValue)] }
    public mutating func setFact(_ cls: ClassID, _ data: A.Data) {
        let root = uf.root(of: cls)
        if analysis.join(&classData[Int(root.rawValue)], data) == .changed, analysisOn { worklist.append(root) }
    }

    @inlinable public init(analysis: A) { self.analysis = analysis }

    public mutating func enableChangeLog() { changeLogOn = true }
    public var changeLogCount: Int { _changeLog.count }
    public func changeLogSlice(from i: Int) -> [ClassID] { i < _changeLog.count ? Array(_changeLog[i...]) : [] }
    public mutating func resetChangeLog() { _changeLog.removeAll(keepingCapacity: true) }

    public mutating func enableDirty() { dirtyOn = true }
    public var dirtyNodes: [(node: ENode<L, S>, cls: ClassID)] { _dirtyNodes }
    public var addedNodes: [(node: ENode<L, S>, cls: ClassID)] { _addedNodes }
    public mutating func resetDirty() { _dirtyNodes.removeAll(keepingCapacity: true); _addedNodes.removeAll(keepingCapacity: true) }

    // MARK: Canonicalization

    /// Canonical form of a node's children (discarding the Ref context).
    @inlinable
    func canonicalNode(_ n: ENode<L, S>) -> ENode<L, S> {
        let (kids, _) = S.canonicalize(n.children, in: uf)
        return ENode(op: n.op, children: kids)
    }

    /// Allocate a class with the given slot interface + fact.
    @inlinable
    mutating func makeClass(freeSlots: [Slot], data: A.Data) -> ClassID {
        let cls = uf.makeSet(slots: freeSlots)
        classNodes.append([])
        classParents.append([])
        classData.append(data)
        return cls
    }

    // MARK: find / queries  (speak the policy's Ref; non-mutating)

    /// Canonical reference, WITH path compression (mutating). Use in the
    /// write/saturation paths.
    @inlinable public mutating func find(_ ref: S.Ref) -> S.Ref {
        S.fromInternal(uf.find(S.toInternal(ref)))
    }
    /// Canonical reference for the read phase. Compresses through the union-find's
    /// reference-backed store (benign), so it stays non-mutating yet amortized O(α).
    @inlinable public func findReadOnly(_ ref: S.Ref) -> S.Ref {
        S.fromInternal(uf.findReadOnly(S.toInternal(ref)))
    }

    @inlinable public func equivalent(_ a: S.Ref, _ b: S.Ref) -> Bool {
        S.classID(of: findReadOnly(a)) == S.classID(of: findReadOnly(b))
    }

    /// Root class id of `cls`, path-compressing through the union-find's reference-backed
    /// store (benign, amortized O(α)). Non-mutating — usable from the read phase.
    @inlinable public func root(of cls: ClassID) -> ClassID { uf.root(of: cls) }

    @inlinable public var nodeCount: Int { uf.count }

    @inlinable public func data(of ref: S.Ref) -> A.Data {
        classData[Int(S.classID(of: findReadOnly(ref)).rawValue)]
    }
    @inlinable public func dataReadOnly(of ref: S.Ref) -> A.Data { data(of: ref) }

    /// A reference to a class invoked on its own (identity) interface —
    /// used to merge two congruent classes (equal interfaces → identity
    /// witness).
    @inlinable func selfRef(_ cls: ClassID) -> S.Ref {
        S.ref(cls, S.identityContext(forSlots: uf.slots(of: cls)))
    }

    // MARK: add

    /// Insert `op(children...)`. Hashcons hit → existing class; else create
    /// a class (with its slot interface), record the node, register parents.
    @inlinable
    public mutating func add(op: L.Op, children: [S.Child]) -> S.Ref {
        precondition(children.count == L.arity(of: op),
            "EGraph.add: \(op) expects \(L.arity(of: op)) children, got \(children.count)")

        let (canonChildren, context) = S.canonicalize(children, in: uf)
        let node = ENode<L, S>(op: op, children: canonChildren)

        if let existing = memo[node] {
            return S.ref(uf.root(of: existing), context)
        }

        var childFacts: [A.Data] = []
        var childClasses: [ClassID] = []
        for child in canonChildren {
            for c in S.classes(in: child) {
                childFacts.append(classData[Int(c.rawValue)])
                childClasses.append(c)
            }
        }
        let cls = makeClass(
            freeSlots: S.freeSlots(of: canonChildren),
            data: analysis.make(op: op, children: childFacts, classes: childClasses)
        )

        classNodes[Int(cls.rawValue)].append(node)
        for child in canonChildren {
            for c in S.classes(in: child) {
                classParents[Int(c.rawValue)].append(Parent(node: node, cls: cls))
            }
        }
        memo[node] = cls
        nodesByOp[op, default: []].append(cls)
        if dirtyOn { _addedNodes.append((node, cls)) }   // a fresh redex to match (node-granular)
        return S.ref(cls, context)
    }

    // MARK: merge

    /// Assert `a == b` (via the union-find's witness). Migrates the loser
    /// into the survivor and schedules congruence repair (NoSlots path).
    @discardableResult @inlinable
    public mutating func merge(_ a: S.Ref, _ b: S.Ref) -> S.Ref {
        // NODE-GRANULAR frontier: the CONSUMER NODES of `a` (the first arg — by every caller's
        // convention the informative redex/value gaining `b`'s structure). Captured BEFORE the union
        // so they are `a`'s own parents, not mixed into a shared survivor's O(N) parent list.
        if dirtyOn {
            let ac = Int(S.classID(of: findReadOnly(a)).rawValue)
            for p in classParents[ac] { _dirtyNodes.append((p.node, uf.root(of: p.cls))) }
        }
        // UNION-BY-SIZE (seed-compile O(N) fix), gated on class size. The lex/token_count driver
        // class accretes O(N) equal nodes and merges every round; with the default `rb`-survives the
        // big class's root id CHURNS every round, defeating materialize's per-class node cursor →
        // O(N²) re-scans. Keeping the larger class as survivor stabilises its id. BUT the matcher
        // merges `merge(redex, reduct)` relying on the REDUCT (=b) surviving; flipping that for a
        // small reduction step stalls higher-order reduction (even/odd/foldl). The two regimes are
        // separated by SIZE: only rebalance once a class is large enough that churn-induced re-scan
        // is the real cost (an amortised-structure threshold) — small reduction merges keep the
        // reduct-survives convention. The dirty frontier was captured from `a` above (unaffected);
        // the representative is restored below, so the matcher's view of the class is unchanged.
        let ra0 = uf.root(of: S.classID(of: findReadOnly(a)))
        let rb0 = uf.root(of: S.classID(of: findReadOnly(b)))
        let na = classNodes[Int(ra0.rawValue)].count, nb = classNodes[Int(rb0.rawValue)].count
        let (u0, u1) = (max(na, nb) >= 64 && na > nb) ? (b, a) : (a, b)   // u1's root survives
        guard let (survivor, loser, witness) = uf.union(S.toInternal(u0), S.toInternal(u1)) else {
            return find(a)
        }
        let s = Int(survivor.rawValue), l = Int(loser.rawValue)
        // Union-by-size guarantees the survivor is the larger (or equal) class, so only the smaller
        // loser is ever copied → O(N log N) total migration. Loser's nodes are translated into the
        // survivor's slot vocabulary (identity witness — the closed common case — needs no translation).
        // Union-by-size keeps the survivor ≥ loser, so only the smaller loser is copied → O(N log N).
        let survOrigCount = classNodes[s].count
        for node in classNodes[l] {
            classNodes[s].append(witness.isIdentity ? node
                                 : ENode(op: node.op, children: S.translate(node.children, by: witness)))
        }
        classNodes[l].removeAll()
        // MATCHER INVARIANT: the class representative (index 0) must be b-root's original first node
        // (the default when rb survives). If `a` survived under union-by-size, that node is the first
        // migrated one — at `survOrigCount`. Restore it to index 0 in O(1).
        if survivor != rb0, survOrigCount < classNodes[s].count { classNodes[s].swapAt(0, survOrigCount) }
        classParents[s].append(contentsOf: classParents[l]); classParents[l].removeAll()
        _ = analysis.join(&classData[s], classData[l])
        worklist.append(survivor)
        if changeLogOn { _changeLog.append(survivor) }
        mergeCounter += 1
        return find(a)
    }
}

// MARK: - Congruence repair (NoSlots path)
//
// Slotted congruence propagation needs witness-translated migration; it
// lands with the slotted matcher (#8). For now `rebuild` is the flat path.

extension EGraph {

    /// Restore congruence after a batch of merges — both policies. Drains
    /// the worklist to a fixpoint (a repair may merge more).
    public mutating func rebuild() {
        drainWorklist()
    }

    /// Drain the merge worklist with incremental congruence repair. Deterministic
    /// order (sorted class ids) so a repair sequence does not depend on hashing.
    mutating func drainWorklist() {
        while !worklist.isEmpty {
            var todo = Set<ClassID>()
            for c in worklist { todo.insert(uf.root(of: c)) }
            worklist.removeAll(keepingCapacity: true)
            for cls in todo.sorted(by: { $0.rawValue < $1.rawValue }) {
                repair(cls)
                if analysisOn { propagateAnalysis(from: cls) }
            }
        }
    }

    /// Re-evaluate the Analysis for the PARENTS of a just-changed class: each parent's fact is re-`make`d
    /// from its children's CURRENT facts (one of which — this class — just resolved), joined into the
    /// parent's class, and if it changed the parent is re-queued so the fact flows further up. This is
    /// the incremental, additive value pass — O(touched), the worklist's natural shape. (No-op unless a
    /// child's resolution actually changes a parent's fact, which `NoAnalysis` never does.)
    mutating func propagateAnalysis(from cls: ClassID) {
        let root = uf.root(of: cls)
        for p in classParents[Int(root.rawValue)] {
            var childData: [A.Data] = []
            var childClasses: [ClassID] = []
            for child in p.node.children {
                for c in S.classes(in: child) {
                    let cr = uf.root(of: c)
                    childData.append(classData[Int(cr.rawValue)]); childClasses.append(cr)
                }
            }
            let newData = analysis.make(op: p.node.op, children: childData, classes: childClasses)
            let pr = uf.root(of: p.cls)
            if analysis.join(&classData[Int(pr.rawValue)], newData) == .changed { worklist.append(pr); _factChanged.append(pr) }
        }
    }

    public mutating func drainFactChanged() -> [ClassID] { let o = _factChanged; _factChanged.removeAll(keepingCapacity: true); return o }
    /// Read the fact-change frontier WITHOUT clearing it — lets several per-round consumers
    /// (pack + materialize) share the same value-arrival frontier, cleared once per round by
    /// `resetFactChanged`. Pack is idempotent on a re-seen class (it tags `.packed`), so peeking
    /// is safe.
    public func peekFactChanged() -> [ClassID] { _factChanged }
    public mutating func resetFactChanged() { _factChanged.removeAll(keepingCapacity: true) }

    /// Enforce the congruence invariant to a FIXPOINT, deterministically. A
    /// guaranteed-complete backstop for the incremental `repair`, which can miss
    /// congruences under some merge orders (the slotted path) — leaving the class
    /// partition incomplete and, because the gap is order-sensitive, flaky under
    /// randomized hashing. Scans nodes in class-id order, groups by canonical form,
    /// and merges any distinct classes that share one, repeating until none remain.
    /// On exit `congruenceViolations()` is empty regardless of hash seed.
    /// Returns whether any merge was performed — so a caller (e.g. `saturate`) can
    /// keep going: a congruence merge may newly enable a rewrite rule.
    @discardableResult
    public mutating func closeCongruence() -> Bool {
        drainWorklist()
        var changedEver = false
        while true {
            var byForm: [ENode<L, S>: ClassID] = [:]
            var toMerge: [(ClassID, ClassID)] = []
            for cid in 0..<classNodes.count {
                let root = uf.root(of: ClassID(UInt32(cid)))
                for node in classNodes[cid] {
                    let canon = canonicalNode(node)
                    if let other = byForm[canon] {
                        if uf.root(of: other) != root { toMerge.append((other, root)) }
                    } else {
                        byForm[canon] = root
                    }
                }
            }
            if toMerge.isEmpty { return changedEver }
            for (a, b) in toMerge {
                let ra = uf.root(of: a), rb = uf.root(of: b)
                if ra != rb { merge(selfRef(ra), selfRef(rb)); changedEver = true }
            }
            drainWorklist()
        }
    }

    mutating func repair(_ cls: ClassID) {
        let parents = classParents[Int(cls.rawValue)]
        classParents[Int(cls.rawValue)].removeAll()

        // Refresh the hashcons for each parent under its canonical form.
        for p in parents {
            memo.removeValue(forKey: p.node)
            memo[canonicalNode(p.node)] = uf.root(of: p.cls)
        }

        // Collapse parents that became congruent. Equal canonical form ⇒
        // equal interfaces ⇒ an identity-witness merge (via selfRef). Track the
        // FIRST-SEEN order so the rebuilt classParents is deterministic — iterating the
        // dict directly is hash-seed-dependent, which left the parent-list order (and thus
        // downstream match/frontier order) varying by seed (the residual determinism bug).
        var newParents: [ENode<L, S>: ClassID] = [:]
        var order: [ENode<L, S>] = []
        for p in parents {
            let canon = canonicalNode(p.node)
            if let prev = newParents[canon] {
                merge(selfRef(uf.root(of: prev)), selfRef(uf.root(of: p.cls)))
            } else {
                newParents[canon] = uf.root(of: p.cls)
                order.append(canon)
            }
        }

        let root = Int(uf.root(of: cls).rawValue)
        for node in order {
            classParents[root].append(Parent(node: node, cls: uf.root(of: newParents[node]!)))
        }
    }
}

// MARK: - Read accessors (for language-specific procedures, e.g. β)

extension EGraph {
    /// Canonical classes that contain a node with this op head.
    public func classes(withOp op: L.Op) -> [ClassID] {
        var seen = Set<ClassID>()
        var out: [ClassID] = []
        for c in nodesByOp[op] ?? [] {
            let r = uf.root(of: c)
            if seen.insert(r).inserted { out.append(r) }
        }
        return out
    }

    /// The nodes stored in a class. Returns the stored array DIRECTLY (COW, O(1)). The previous
    /// `.map` into fresh `(op:, children:)` tuples allocated the whole class on EVERY call, which on
    /// an accreted class (O(N) equal nodes) read O(N) times was a dominant O(N²) cost. `ENode.op`/
    /// `.children` match the old tuple labels, so callers are source-compatible.
    @inlinable public func nodes(of cls: ClassID) -> ContiguousArray<ENode<L, S>> {
        classNodes[Int(uf.root(of: cls).rawValue)]
    }

    /// INCREMENTAL iteration of the `nodesByOp[op]` append-log: the count, and the
    /// (current root of the) entry at an index. Lets a caller process only NEW nodes
    /// since a cursor — the basis of an incremental scan (e.g. the materialize loop).
    public func opNodeCount(_ op: L.Op) -> Int { (nodesByOp[op]?.count) ?? 0 }
    public func opNodeRoot(_ op: L.Op, at i: Int) -> ClassID? {
        guard let arr = nodesByOp[op], i < arr.count else { return nil }
        return uf.root(of: arr[i])
    }

    /// The (current roots of the) parent classes that reference `cls` — i.e. nodes that
    /// have `cls` as a child. After a class changes, its parents may newly match a rule.
    public func parentRoots(of cls: ClassID) -> [ClassID] {
        classParents[Int(uf.root(of: cls).rawValue)].map { uf.root(of: $0.cls) }
    }

    /// The parent NODES of `cls` (the specific node + its current class root) — node-granular, so a
    /// consumer can examine the exact parent that references `cls` WITHOUT scanning the parent class's
    /// (possibly O(N) accreted) node list. Used by incremental β to find the application whose function
    /// just became a binder.
    public func parentNodes(of cls: ClassID) -> [(node: ENode<L, S>, cls: ClassID)] {
        classParents[Int(uf.root(of: cls).rawValue)].map { (node: $0.node, cls: uf.root(of: $0.cls)) }
    }

    /// A reference to a class invoked on its own (identity) interface.
    public func selfReference(_ cls: ClassID) -> S.Ref { selfRef(uf.root(of: cls)) }
}

// MARK: - Convenience: no-analysis construction (any slot policy)

extension EGraph where A == NoAnalysis<L> {
    @inlinable public init() { self.init(analysis: NoAnalysis()) }
}
