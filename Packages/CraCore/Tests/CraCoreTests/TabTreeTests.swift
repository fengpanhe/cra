@testable import CraCore
import Foundation
import Testing

struct TabTreeTests {
    struct Fixture {
        var list = SidebarItem.container(.today(spaceID: UUID()))
        var items: [UUID: SidebarItem] = [:]

        mutating func add(_ parent: UUID? = nil, referrer: UUID? = nil) -> UUID {
            var row = SidebarItem.tab("https://example.com", parent: list.id)
            var data = row.tab!
            data.treeParentID = parent
            data.referrerID = referrer
            row.data = .tab(data)
            list.children.append(row.id)
            items[row.id] = row
            return row.id
        }

        func tree(infer: Bool = false) -> TabTreeIndex {
            TabTreeIndex(list, infer: infer) { items[$0] }
        }
    }

    @Test func projectionAndMovement() {
        var f = Fixture()
        let a = f.add(), b = f.add(a), d = f.add(b), c = f.add(a), e = f.add()
        let tree = f.tree()
        #expect(tree.rows[a]?.descendantCount == 3)
        #expect(tree.rows[d]?.depth == 2)
        #expect(Array(tree.visibleIndices(collapsed: [b])) == [0, 1, 3, 4])
        #expect(Array(tree.visibleIndices(collapsed: [a, b])) == [0, 4])
        #expect(Array(tree.visibleIndices(in: 1..<4, collapsed: [b])) == [1, 3])
        #expect(tree.displayedRow(b, collapsed: [b])?.isCollapsed == true)
        #expect(tree.displayedRow(b, collapsed: [])?.isCollapsed == false)
        #expect(Array(tree.visibleIndices(collapsed: [])) == Array(0..<5))
        #expect(tree.ancestors(of: d) == [b, a])
        #expect(tree.roots(of: [d, b, c]) == [b, c])
        let move = TabTreeEdits.move([d, b], to: .child(e), in: tree)
        #expect(move?.order == [a, c, e, b, d])
        #expect(move?.parent == e)
        #expect(TabTreeEdits.move([b], to: .root(at: 5), in: tree)?.order == [a, c, e, b, d])
        #expect(TabTreeEdits.move([e], to: .root(at: 2), in: tree) == nil)
        #expect(TabTreeEdits.move([b], to: .child(d), in: tree) == nil)
        #expect(TabTreeEdits.move([c], to: .indent, in: tree)?.parent == b)
        #expect(TabTreeEdits.move([d], to: .promote, in: tree)?.parent == a)
        #expect(TabTreeEdits.move([d], to: .detach, in: tree)?.order == [a, b, c, d, e])
        #expect(TabTreePlacement.insertion(.before(a), in: tree) == .init(parent: nil, index: 0))
        #expect(TabTreePlacement.insertion(.after(a), in: tree) == .init(parent: nil, index: 4))
        #expect(TabTreePlacement.insertion(.child(a), in: tree) == .init(parent: a, index: 4))
        #expect(TabTreePlacement.insertion(.before(b), in: tree) == .init(parent: a, index: 1))
        #expect(TabTreePlacement.insertion(.after(b), in: tree) == .init(parent: a, index: 3))
        #expect(TabTreePlacement.insertion(.child(b), in: tree) == .init(parent: b, index: 3))
        #expect(TabTreePlacement.insertion(.root(at: 4), in: tree) == .init(parent: nil, index: 4))
        #expect(TabTreePlacement.insertion(.root(at: 2), in: tree) == nil)
        #expect(TabTreePlacement.insertion(.promote, in: tree) == nil)
    }

    @Test func guidesEndOnLastDirectChild() {
        var f = Fixture()
        let root = f.add(), first = f.add(root), one = f.add(first), two = f.add(first)
        let last = f.add(root), leaf = f.add(last)
        _ = f.add()
        let tree = f.tree()
        #expect(tree.continuingGuideLevels(for: root).isEmpty)
        #expect(tree.continuingGuideLevels(for: first) == [0])
        #expect(tree.continuingGuideLevels(for: one) == [1, 0])
        #expect(tree.continuingGuideLevels(for: two) == [0])
        #expect(tree.continuingGuideLevels(for: last).isEmpty)
        #expect(tree.continuingGuideLevels(for: leaf).isEmpty)
    }

    @Test func boundariesAndInference() {
        var f = Fixture()
        let a = f.add(), b = f.add(referrer: a)
        let split = SidebarItem.split(parent: f.list.id)
        f.items[split.id] = split
        f.list.children.append(split.id)
        let c = f.add(a, referrer: a), d = f.add(UUID())
        #expect(f.tree().rows[b]?.parentID == nil)
        #expect(f.tree(infer: true).rows[b]?.parentID == a)
        #expect(Array(f.tree(infer: true).visibleIndices(collapsed: [a])) == [0, 2, 3, 4])
        #expect(f.tree(infer: true).rows[c]?.parentID == nil)
        #expect(f.tree().rows[c]?.parentID == nil)
        #expect(f.tree().rows[d]?.parentID == nil)
        var data = f.items[a]!.tab!
        data.treeParentID = b
        f.items[a]?.data = .tab(data)
        #expect(f.tree().rows[a]?.parentID == nil)
    }

    @Test func deepTreeUsesAnIterativeWalk() {
        var f = Fixture()
        let root = f.add()
        var last = root
        for _ in 1..<5000 { last = f.add(last) }
        let tree = f.tree()
        #expect(tree.rows[root]?.descendantCount == 4999)
        #expect(tree.rows[last]?.depth == 4999)
        #expect(Array(tree.visibleIndices(collapsed: [root])) == [0])
    }

    @Test @MainActor func cacheFollowsStructureOnly() {
        let table = ItemTable()
        var f = Fixture(), other = Fixture()
        let a = f.add(), b = f.add(a)
        _ = other.add()
        for list in [f, other] {
            table[list.list.id] = list.list
            for (id, item) in list.items { table[id] = item }
            _ = table.treeIndex(in: list.list.id)
        }
        #expect(table.treeBuildCount == 2)
        table[b]?.title = "New title"
        #expect(table.treeIndex(in: f.list.id)?.rows[b]?.parentID == a)
        #expect(table.treeBuildCount == 2)
        var data = f.items[b]!.tab!
        data.treeParentID = nil
        table[b]?.data = .tab(data)
        #expect(table.treeIndex(in: f.list.id)?.rows[a]?.descendantCount == 0)
        _ = table.treeIndex(in: other.list.id)
        #expect(table.treeBuildCount == 3)
        table[f.list.id]?.children.reverse()
        #expect(table.treeIndex(in: f.list.id)?.order == [b, a])
        #expect(table.treeBuildCount == 4)
    }

    @Test @MainActor func inferredEdgesReuseNormalizedIndex() {
        let table = ItemTable()
        var f = Fixture()
        let a = f.add(), b = f.add(referrer: a)
        table[f.list.id] = f.list
        for (id, item) in f.items { table[id] = item }
        _ = table.takeChangedLists()
        var invalid = Set<UUID>()
        table.repairTree(in: f.list.id, eligible: true, infer: true, invalid: &invalid)
        #expect(table[b]?.tab?.treeParentID == a)
        #expect(table.treeIndex(in: f.list.id)?.rows[b]?.parentID == a)
        #expect(table.treeBuildCount == 1)
        #expect(table.takeChangedLists().isEmpty)
        #expect(invalid == [b])
    }

    @Test func guideLayoutHandlesSmallAndCappedIndents() {
        let standard = TabTreeGuideLayout.compute(depth: 2, step: 16, maxOffset: 200, faviconWidth: 16, continuing: [0])
        #expect(standard.offset == 32)
        #expect(standard.verticalXs == [8])
        #expect(standard.elbowX == 24)
        #expect(standard.elbowEnd == 30)
        #expect(!standard.elbowContinues)

        // Small indent keeps ancestor columns consistently spaced without drifting left of the container.
        let small = TabTreeGuideLayout.compute(depth: 2, step: 6, maxOffset: 200, faviconWidth: 16, continuing: [0])
        #expect(small.offset == 12)
        #expect(small.verticalXs == [3])
        #expect(small.elbowX == 9)
        #expect(small.elbowEnd == 10)

        // Deep capped chains clamp the elbow onto the deepest visible rail instead of dropping it.
        let capped = TabTreeGuideLayout.compute(depth: 10, step: 16, maxOffset: 80, faviconWidth: 16, continuing: [0, 9])
        #expect(capped.offset == 80)
        #expect(capped.verticalXs == [8])
        #expect(capped.elbowX == 72)
        #expect(capped.elbowEnd == 78)
        #expect(capped.elbowContinues)

        let zero = TabTreeGuideLayout.compute(depth: 2, step: 0, maxOffset: 200, faviconWidth: 16, continuing: [0])
        #expect(zero.elbowX == nil && zero.verticalXs.isEmpty)
        #expect(TabTreeMetrics.badgeText(for: 3) == "3")
        #expect(TabTreeMetrics.badgeText(for: 99) == "99")
        #expect(TabTreeMetrics.badgeText(for: 100) == "99+")
    }

    @Test func coding() throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        let legacy = try decoder.decode(WindowSession.self, from: Data("{}".utf8))
        #expect(legacy.collapsedTreeTabs.isEmpty)
        var window = legacy
        window.collapsedTreeTabs.insert(UUID())
        let restored = try decoder.decode(WindowSession.self, from: encoder.encode(window))
        #expect(restored.collapsedTreeTabs == window.collapsedTreeTabs)
        var tab = TabData(url: "https://example.com")
        tab.treeParentID = UUID()
        let saved = try decoder.decode(TabData.self, from: encoder.encode(tab))
        #expect(saved.treeParentID == tab.treeParentID)
    }
}
