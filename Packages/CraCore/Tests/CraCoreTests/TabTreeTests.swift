import CraCore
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

        func tree(_ collapsed: Set<UUID> = [], infer: Bool = false) -> TabTreeIndex {
            TabTreeIndex(list, collapsed: collapsed, infer: infer) { items[$0] }
        }
    }

    @Test func projectionAndMovement() {
        var f = Fixture()
        let a = f.add(), b = f.add(a), d = f.add(b), c = f.add(a), e = f.add()
        let tree = f.tree([b])
        #expect(tree.rows[a]?.descendantCount == 3)
        #expect(tree.rows[d]?.depth == 2)
        #expect(tree.rows[d]?.isVisible == false)
        #expect(tree.rows[c]?.isVisible == true)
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
        let tree = f.tree([root])
        #expect(tree.rows[root]?.descendantCount == 4999)
        #expect(tree.rows[last]?.depth == 4999)
        #expect(tree.rows[last]?.isVisible == false)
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
