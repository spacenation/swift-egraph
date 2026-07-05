// SPDX-License-Identifier: MIT
//
// Cost.swift — cost-directed extraction.
//
// FUNDAMENTAL #9: saturation fills a class with many EQUAL forms; cost
// extraction picks the cheapest. Because every form in a class is proven
// equal, extraction can only ever choose a slower-but-correct term — never
// a wrong one. Swap the `CostFn` (instruction cost, code size, AST size)
// and the *same* graph yields a different optimal term. That's the whole
// "find the best variant by cost" story.

public protocol CostFn<L> {
    associatedtype L: Language
    associatedtype Cost: Comparable
    /// Cost of a node = its op's local cost combined with its children's
    /// (already-minimal) costs.
    func cost(_ op: L.Op, children: [Cost]) -> Cost
}

/// Default: total node count (smaller term wins).
public struct AstSize<L: Language>: CostFn {
    public typealias Cost = Int
    @inlinable public init() {}
    @inlinable public func cost(_ op: L.Op, children: [Int]) -> Int {
        children.reduce(1, +)
    }
}

extension EGraph where S == NoSlots {
    /// Extract the minimum-cost term in `root`'s class, per `costFn`.
    /// Bottom-up DP to a fixpoint, then reconstruct. Cycle-safe: a class
    /// reachable only through itself never gets a finite cost, so it's
    /// skipped (returns nil if the root is such a class).
    public mutating func extract<C: CostFn>(
        _ root: ClassID, using costFn: C
    ) -> Term<L>? where C.L == L {
        let n = uf.count
        var bestCost = [C.Cost?](repeating: nil, count: n)
        var bestNode = [ENode<L, S>?](repeating: nil, count: n)

        // DP: a node gets a cost once ALL its children have costs. Repeat
        // until nothing improves. Costs only decrease → terminates.
        var changed = true
        while changed {
            changed = false
            for cid in 0..<n {
                let idx = Int(find(ClassID(UInt32(cid))).rawValue)
                for node in classNodes[idx] {
                    var childCosts: [C.Cost] = []
                    childCosts.reserveCapacity(node.children.count)
                    var ready = true
                    for ch in node.children {
                        if let c = bestCost[Int(find(ch).rawValue)] {
                            childCosts.append(c)
                        } else { ready = false; break }
                    }
                    if !ready { continue }
                    let c = costFn.cost(node.op, children: childCosts)
                    if let existing = bestCost[idx] {
                        if c < existing { bestCost[idx] = c; bestNode[idx] = node; changed = true }
                    } else {
                        bestCost[idx] = c; bestNode[idx] = node; changed = true
                    }
                }
            }
        }
        return reconstruct(find(root), bestNode)
    }

    private mutating func reconstruct(
        _ cls: ClassID, _ bestNode: [ENode<L, S>?]
    ) -> Term<L>? {
        guard let node = bestNode[Int(find(cls).rawValue)] else { return nil }
        var kids: [Term<L>] = []
        kids.reserveCapacity(node.children.count)
        for ch in node.children {
            guard let t = reconstruct(ch, bestNode) else { return nil }
            kids.append(t)
        }
        return .node(node.op, kids)
    }
}
