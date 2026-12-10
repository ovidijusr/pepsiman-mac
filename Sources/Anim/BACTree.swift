import PepsiContracts

/// Parent table of a `.bac` hierarchy, rebuilt from the DFS pre-order flags
/// (specs/anim.md §1.2): `flag0` = has child, `flag1` = has next sibling.
public enum BACTree {
    /// Parent of the part(s) attached to the model's own root node.
    public static let root = -1

    /// One entry per part. A parent always precedes its children, so a single
    /// forward pass composes the whole tree.
    /// Returns nil if the flags do not describe exactly `parts.count` nodes.
    public static func parents(of parts: [BACPart]) -> [Int]? {
        var parents: [Int] = []
        var overrun = false

        func level(parent: Int) {
            var more = true
            while more {
                let i = parents.count
                guard i < parts.count else { overrun = true; return }
                parents.append(i == 0 ? root : parent)
                if parts[i].flag0 != 0 { level(parent: i) }
                more = parts[i].flag1 != 0 && !overrun
            }
        }

        // The original starts with parent index 0, so a sibling of part 0 would hang off part 0.
        if !parts.isEmpty { level(parent: 0) }
        return overrun || parents.count != parts.count ? nil : parents
    }
}
