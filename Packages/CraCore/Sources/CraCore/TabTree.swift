import CoreGraphics
import Foundation

public enum TabTreeMetrics {
    public static let foldDuration: TimeInterval = 0.18
    public static let maxContentReserve: CGFloat = 180
    public static let guideGap: CGFloat = 2
    public static let collapsedBackdropCorner: CGFloat = 5
    public static let collapsedBackdropAlpha: CGFloat = 0.58
    public static let collapsedBackdropHoverAlpha: CGFloat = 0.72
    public static let collapsedCountCorner: CGFloat = 4.5
    public static let collapsedCountBackdropAlpha: CGFloat = 0.86
    public static let collapsedCountFontSize: CGFloat = 8.5

    public static func badgeText(for count: Int) -> String {
        count > 99 ? "99+" : String(max(0, count))
    }
}

/// Pure guide geometry in row-local coordinates starting at the row's base leading edge.
/// Keeps every ancestor rail aligned across all indent widths and preserves an elbow when capped.
public struct TabTreeGuideLayout: Equatable, Sendable {
    public let offset: CGFloat
    public let width: CGFloat
    public let verticalXs: [CGFloat]
    public let elbowX: CGFloat?
    public let elbowEnd: CGFloat
    public let elbowContinues: Bool

    public static let empty = Self(offset: 0, width: 0, verticalXs: [], elbowX: nil, elbowEnd: 0, elbowContinues: false)

    public init(offset: CGFloat, width: CGFloat, verticalXs: [CGFloat],
                elbowX: CGFloat?, elbowEnd: CGFloat, elbowContinues: Bool) {
        self.offset = offset
        self.width = width
        self.verticalXs = verticalXs
        self.elbowX = elbowX
        self.elbowEnd = elbowEnd
        self.elbowContinues = elbowContinues
    }

    public static func compute(depth: Int, step: CGFloat, maxOffset: CGFloat,
                               faviconWidth: CGFloat, continuing: [Int]) -> Self {
        guard depth > 0, step > 0 else { return .empty }
        let cappedMax = max(0, maxOffset)
        let offset = min(CGFloat(depth) * step, cappedMax)
        let elbowEnd = max(0, offset - TabTreeMetrics.guideGap)
        let origin = min(faviconWidth / 2, step / 2)
        func colX(_ level: Int) -> CGFloat { CGFloat(level) * step + origin }

        var verticals: [CGFloat] = []
        var seen = Set<CGFloat>()
        for level in continuing where level >= 0 {
            let x = colX(level)
            if x <= elbowEnd, seen.insert(x).inserted { verticals.append(x) }
        }
        verticals.sort()

        let parentLevel = depth - 1
        let rawParentX = colX(parentLevel)
        let elbowX: CGFloat?
        let elbowContinues: Bool
        if rawParentX <= elbowEnd {
            elbowX = rawParentX
            elbowContinues = continuing.contains(parentLevel)
        } else if elbowEnd >= origin {
            let fittingLevel = Int(((elbowEnd - origin) / step).rounded(.down))
            elbowX = colX(max(0, fittingLevel))
            elbowContinues = continuing.contains(parentLevel) || continuing.contains(fittingLevel)
        } else if elbowEnd > 0 {
            elbowX = max(0, elbowEnd - min(step, 4))
            elbowContinues = continuing.contains(parentLevel)
        } else {
            elbowX = nil
            elbowContinues = false
        }
        return Self(offset: offset, width: offset, verticalXs: verticals,
                    elbowX: elbowX, elbowEnd: elbowEnd, elbowContinues: elbowContinues)
    }
}

/// The stored order stays authoritative. Only an ancestor still on the open path can
/// parent the next tab. A group header or split closes that path.
public struct TabTreeIndex {
    public struct Row: Equatable {
        public let id: UUID
        public let parentID: UUID?
        public let depth: Int
        public var subtreeRange: Range<Int>
        public var descendantCount: Int { subtreeRange.count - 1 }
        /// Only presentation copies carry a disclosure state. Cached rows are window independent.
        public fileprivate(set) var isCollapsed = false
    }

    public let order: [UUID]
    public private(set) var rows: [UUID: Row] = [:]

    public init(_ container: SidebarItem, infer: Bool = false,
                item: (UUID) -> SidebarItem?) {
        order = container.children
        var path: [UUID] = []
        for (i, id) in order.enumerated() {
            let child = item(id)
            let tab = child?.parentID == container.id ? child?.tab : nil
            let candidate = infer ? tab?.referrerID : tab?.treeParentID
            let parent = candidate.flatMap { rows[$0] }.flatMap { row in
                row.depth < path.count && path[row.depth] == row.id ? row : nil
            }
            let depth = parent.map { $0.depth + 1 } ?? 0
            while path.count > depth {
                let last = path.removeLast()
                if let row = rows[last] { rows[last]?.subtreeRange = row.subtreeRange.lowerBound..<i }
            }
            guard tab != nil, rows[id] == nil else { continue }
            rows[id] = Row(id: id, parentID: parent?.id, depth: depth, subtreeRange: i..<order.count)
            path.append(id)
        }
    }

    /// Emits original child offsets (including folders and splits), so a drop among
    /// visible rows still addresses the correct slot in the stored list.
    public func visibleIndices(in range: Range<Int>? = nil, collapsed: Set<UUID>) -> some Sequence<Int> {
        let bounds = range?.clamped(to: order.indices) ?? order.indices
        return sequence(state: bounds.lowerBound) { i -> Int? in
            guard i < bounds.upperBound else { return nil }
            let current = i
            i += 1
            if !collapsed.isEmpty {
                let id = order[current]
                if collapsed.contains(id), let row = rows[id] { i = max(i, row.subtreeRange.upperBound) }
            }
            return current
        }
    }

    public func displayedRow(_ id: UUID, collapsed: Set<UUID>) -> Row? {
        guard var row = rows[id] else { return nil }
        row.isCollapsed = row.descendantCount > 0 && collapsed.contains(id)
        return row
    }

    public func branch(of id: UUID) -> ArraySlice<UUID> {
        guard let row = rows[id] else { return [] }
        return order[row.subtreeRange]
    }

    /// Columns that continue below this row. A parent's line ends at its
    /// last direct child, even when that child has descendants of its own.
    /// Compute only for mounted rows to keep deep trees linear in storage.
    public func continuingGuideLevels(for id: UUID) -> [Int] {
        guard var child = rows[id] else { return [] }
        var levels: [Int] = []
        while let parentID = child.parentID, let parent = rows[parentID] {
            if child.subtreeRange.upperBound < parent.subtreeRange.upperBound {
                levels.append(parent.depth)
            }
            child = parent
        }
        return levels
    }

    public func ancestors(of id: UUID) -> [UUID] {
        var result: [UUID] = []
        var cursor = rows[id]?.parentID
        while let p = cursor { result.append(p); cursor = rows[p]?.parentID }
        return result
    }

    public func roots(of selection: Set<UUID>) -> [UUID] {
        var roots: [UUID] = [], end = 0
        for (i, id) in order.enumerated() where i >= end && selection.contains(id) {
            guard let row = rows[id] else { continue }
            roots.append(id)
            end = row.subtreeRange.upperBound
        }
        return roots
    }
}

public enum TabTreeDrop: Equatable {
    case before(UUID), after(UUID), child(UUID), root(at: Int), promote, indent, detach
}

public struct TabTreePlacement: Equatable {
    public let parent: UUID?
    public let index: Int

    /// Resolves where an external item (link, copy, or branch from another container) lands in `tree`.
    public static func insertion(_ drop: TabTreeDrop, in tree: TabTreeIndex) -> Self? {
        switch drop {
        case .before(let id), .after(let id), .child(let id):
            guard let target = tree.rows[id] else { return nil }
            return Self(parent: drop == .child(id) ? id : target.parentID,
                        index: drop == .before(id) ? target.subtreeRange.lowerBound : target.subtreeRange.upperBound)
        case .root(let index):
            guard (0...tree.order.count).contains(index),
                  index == tree.order.count || tree.rows[tree.order[index]]?.parentID == nil else { return nil }
            return Self(parent: nil, index: index)
        case .promote, .indent, .detach:
            return nil
        }
    }

    public static func destination(_ drop: TabTreeDrop, source: UUID, tree: TabTreeIndex) -> Self? {
        guard let row = tree.rows[source] else { return nil }
        switch drop {
        case .before(let id), .after(let id), .child(let id):
            guard let target = tree.rows[id], !row.subtreeRange.contains(target.subtreeRange.lowerBound) else { return nil }
            return insertion(drop, in: tree)
        case .root:
            return insertion(drop, in: tree)
        case .promote, .detach:
            guard let parent = row.parentID else { return nil }
            let anchor = drop == .promote ? parent : tree.ancestors(of: source).last ?? parent
            return destination(.after(anchor), source: source, tree: tree)
        case .indent:
            var i = row.subtreeRange.lowerBound
            while i > 0, let previous = tree.rows[tree.order[i - 1]] {
                if previous.depth < row.depth { return nil }
                if previous.depth == row.depth { return destination(.child(previous.id), source: source, tree: tree) }
                i -= 1
            }
            return nil
        }
    }
}

public enum TabTreeEdits {
    public struct Move {
        public let order: [UUID]
        public let roots: [UUID]
        public let parent: UUID?
    }

    public static func move(_ ids: [UUID], to drop: TabTreeDrop, in tree: TabTreeIndex) -> Move? {
        let roots = tree.roots(of: Set(ids))
        guard let first = roots.first, ids.allSatisfy({ tree.rows[$0] != nil }),
              let slot = TabTreePlacement.destination(drop, source: first, tree: tree) else { return nil }
        let moving = roots.flatMap { tree.branch(of: $0) }
        let members = Set(moving)
        switch drop {
        case .child(let id), .before(let id), .after(let id):
            guard !members.contains(id) else { return nil }
        case .root: break
        default: guard roots.count == 1 else { return nil }
        }
        let before = tree.order.prefix(slot.index).filter { !members.contains($0) }
        let after = tree.order.dropFirst(slot.index).filter { !members.contains($0) }
        return Move(order: Array(before) + moving + Array(after), roots: roots, parent: slot.parent)
    }
}
