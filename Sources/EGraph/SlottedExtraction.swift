// SPDX-License-Identifier: MIT
//
// SlottedExtraction.swift — pull a slotted normal form out as a term (#2).
//
// Like flat extraction (Cost.swift) but the output carries binder
// structure, and reconstruction applies renamings so the extracted term's
// slots land in the root's context. Min-cost (AST size) per class picks
// the normal form out of a class that also holds its redexes.

/// A concrete slotted term (extraction output). `.ref`s are inlined as
/// sub-terms; binders/slots are preserved.
public indirect enum SlotTerm<L: Language>: Hashable, Sendable {
    case node(L.Op, [SlotTermChild<L>])
}

public indirect enum SlotTermChild<L: Language>: Hashable, Sendable {
    case term(SlotTerm<L>)        // an inlined sub-term (was a `.ref`)
    case bind(Slot, SlotTermChild<L>)
    case slot(Slot)
}

extension EGraph where S == Slotted {

    /// Extract the minimum-size term in `ref`'s class. Cycle-safe (a class
    /// reachable only through itself gets no finite cost → nil).
    /// `nodeCost` weights each operator (default 1 each → minimum AST size).
    /// A caller can pass a higher weight for operators it wants to avoid (e.g. a
    /// reducible/redex head), so a class that holds both a redex and its normal
    /// form extracts the normal form (or, generally, the cheapest equivalent).
    public func extractSlotted(_ ref: RenamedId, nodeCost: (L.Op) -> Int = { _ in 1 }) -> SlotTerm<L>? {
        let n = uf.count
        var bestCost = [Int?](repeating: nil, count: n)
        var bestIdx  = [Int?](repeating: nil, count: n)   // index into classNodes[cls]

        var changed = true
        while changed {
            changed = false
            for cid in 0..<n {
                let cls = Int(uf.root(of: ClassID(UInt32(cid))).rawValue)
                for (idx, node) in classNodes[cls].enumerated() {
                    var cost = nodeCost(node.op)
                    var ready = true
                    for child in node.children {
                        if let c = childCost(child, bestCost) { cost += c }
                        else { ready = false; break }
                    }
                    if !ready { continue }
                    if bestCost[cls] == nil || cost < bestCost[cls]! {
                        bestCost[cls] = cost; bestIdx[cls] = idx; changed = true
                    }
                }
            }
        }
        return reconstruct(ref, bestIdx)
    }

    private func childCost(_ child: SlotChild, _ bestCost: [Int?]) -> Int? {
        switch child {
        case .slot:               return 0
        case .bind(_, let inner): return childCost(inner, bestCost)
        case .ref(let rid):       return bestCost[Int(uf.root(of: rid.classID).rawValue)]
        }
    }

    private func reconstruct(_ ref: RenamedId, _ bestIdx: [Int?]) -> SlotTerm<L>? {
        let cls = Int(uf.root(of: ref.classID).rawValue)
        guard let idx = bestIdx[cls], idx < classNodes[cls].count else { return nil }
        let node = classNodes[cls][idx]
        var kids: [SlotTermChild<L>] = []
        kids.reserveCapacity(node.children.count)
        for child in node.children {
            guard let k = reconstructChild(child, ref.renaming, bestIdx) else { return nil }
            kids.append(k)
        }
        return .node(node.op, kids)
    }

    private func reconstructChild(
        _ child: SlotChild, _ r: Renaming, _ bestIdx: [Int?]
    ) -> SlotTermChild<L>? {
        switch child {
        case .slot(let s):
            return .slot(r.apply(s) ?? s)
        case .bind(let b, let inner):
            guard let i = reconstructChild(inner, r, bestIdx) else { return nil }
            return .bind(b, i)
        case .ref(let rid):
            let lifted = RenamedId(rid.classID, r.compose(rid.renaming))
            guard let t = reconstruct(lifted, bestIdx) else { return nil }
            return .term(t)
        }
    }
}
