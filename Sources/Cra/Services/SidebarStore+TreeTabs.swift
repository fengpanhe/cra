import Foundation

extension SidebarStore {
    func treeContainer(_ id: UUID) -> SidebarItem? {
        guard let list = items[id] else { return nil }
        if case .today? = list.container { return list }
        // Manual groups on folder cards are plain folders in Today.
        guard list.isFolder, !list.isLiveFolder, case .today? = rootContainer(of: id) else { return nil }
        return list
    }

    func treeIndex(in id: UUID) -> TabTreeIndex? {
        guard settings.treeTabsEnabled, treeContainer(id) != nil else { return nil }
        return items.treeIndex(in: id)
    }

    /// Only visit children a window actually lists. Keep the same traversal for
    /// selection, shortcuts and close successors as the AppKit list.
    func listedChildren(of id: UUID, window w: UUID?) -> [SidebarItem] {
        guard settings.treeTabsEnabled, let tree = treeIndex(in: id) else { return children(of: id) }
        let folds = treeWindowState(w).collapsedTreeTabs
        return tree.visibleIndices(collapsed: folds).compactMap { items[tree.order[$0]] }
    }

    func treeForTab(_ id: UUID) -> TabTreeIndex? {
        guard settings.treeTabsEnabled, let p = items[id]?.parentID,
              let tree = treeIndex(in: p), tree.rows[id] != nil else { return nil }
        return tree
    }

    func treeSlot(from id: UUID, space: UUID, window: UUID?) -> LinkTabPlacement.Slot? {
        guard settings.treeTabsEnabled, spaceID(ofItem: id) == space, let p = items[id]?.parentID,
              let row = treeIndex(in: p)?.rows[id] else { return nil }
        return .init(parent: p, index: row.subtreeRange.upperBound)
    }

    /// Places a duplicated tab after its entire subtree as a sibling so duplicating a parent never splits its children.
    func treeDuplicatePlacement(of id: UUID, in parent: UUID) -> (index: Int, treeParent: UUID?)? {
        guard settings.treeTabsEnabled, let tree = treeIndex(in: parent), let row = tree.rows[id] else { return nil }
        return (row.subtreeRange.upperBound, row.parentID)
    }

    /// Expands cross-container moves (folder drops, Move to Space, New Group) to carry full branches without duplicates.
    func treeMoveTargets(_ ids: [UUID], expandBranches: Bool = true) -> [UUID] {
        guard settings.treeTabsEnabled, expandBranches else { return ids }
        let requested = Set(ids)
        var seen = Set<UUID>(), result: [UUID] = []
        for id in ids {
            if let tree = treeForTab(id), tree.ancestors(of: id).contains(where: requested.contains) { continue }
            guard seen.insert(id).inserted else { continue }
            result.append(id)
            if let tree = treeForTab(id) {
                for child in tree.branch(of: id).dropFirst() where seen.insert(child).inserted {
                    result.append(child)
                }
            }
        }
        return result
    }

    func treeTabsSettingChanged(from old: AppSettings) {
        guard settings.treeTabsEnabled && !old.treeTabsEnabled else { return }
        repairTreeLists(all: true)
        touch()
    }

    func setTreeParent(_ parent: UUID?, for id: UUID) {
        guard var tab = items[id]?.tab, tab.treeParentID != parent else { return }
        tab.treeParentID = parent
        items[id]?.data = .tab(tab)
    }

    /// Imports and group edits can change membership without going through a tab drag.
    /// Trust the new order, cutting edges that would hide unrelated rows.
    func repairTreeLists(all: Bool = false) {
        var lists = items.takeChangedLists()
        let infer = settings.treeTabsEnabled && !settings.treeTabsInitialized
        guard settings.treeTabsEnabled || settings.treeTabsInitialized else { return }
        if all || infer {
            lists.formUnion(items.values.filter { !$0.children.isEmpty }.map(\.id))
        }
        var invalid = Set<UUID>()
        for id in lists {
            guard let container = items[id] else { invalid.insert(id); continue }
            if container.isTab { continue }
            items.repairTree(in: id, eligible: treeContainer(id) != nil, infer: infer, invalid: &invalid)
        }
        for w in prefs.windows where !w.collapsedTreeTabs.isDisjoint(with: invalid) {
            updateWindow(w.id) { $0.collapsedTreeTabs.subtract(invalid) }
        }
        if infer { settings.treeTabsInitialized = true }
        if !lists.isEmpty, settings.treeTabsEnabled {
            for session in prefs.windows where !session.collapsedTreeTabs.isEmpty {
                if let active = selectedTabID(window: session.id) { revealTreeTab(active, window: session.id) }
            }
        }
    }

    func revealTreeTab(_ id: UUID, window w: UUID) {
        guard settings.treeTabsEnabled, !window(w).collapsedTreeTabs.isEmpty,
              let tree = treeForTab(id) else { return }
        let ancestors = tree.ancestors(of: id)
        guard !window(w).collapsedTreeTabs.isDisjoint(with: ancestors) else { return }
        updateWindow(w) { $0.collapsedTreeTabs.subtract(ancestors) }
    }

    func toggleTreeBranch(_ id: UUID, window w: UUID) {
        guard let tree = treeForTab(id), let row = tree.rows[id], row.descendantCount > 0 else { return }
        if window(w).collapsedTreeTabs.contains(id) {
            updateWindow(w) { $0.collapsedTreeTabs.remove(id) }
        } else {
            if let active = selectedTabID(window: w), active != id, let activeRow = tree.rows[active],
               row.subtreeRange.contains(activeRow.subtreeRange.lowerBound) {
                selectTab(id, window: w)
                guard selectedTabID(window: w) == id else { return }
            }
            updateWindow(w) { $0.collapsedTreeTabs.insert(id) }
        }
    }

    func collapseOtherTreeBranches(in sid: UUID, keeping keep: UUID? = nil, window w: UUID) {
        guard let space = space(sid), settings.treeTabsEnabled else { return }
        let active = selectedTabID(in: sid, window: w)
        var ids = Set<UUID>(), pending = [space.todayContainerID], visited = Set<UUID>()
        while let p = pending.popLast() {
            guard visited.insert(p).inserted, let container = items[p] else { continue }
            pending += container.children.filter { items[$0]?.isFolder == true }
            guard let tree = treeIndex(in: p) else { continue }
            let protected = Set([active, keep].compactMap { $0 }.map { tree.ancestors(of: $0).last ?? $0 })
            for row in tree.rows.values where row.depth == 0 && row.descendantCount > 0 && !protected.contains(row.id) {
                ids.insert(row.id)
            }
        }
        updateWindow(w) { $0.collapsedTreeTabs.formUnion(ids) }
    }

    func moveTreeBranches(_ ids: [UUID], to drop: TabTreeDrop, window w: UUID) {
        guard let first = ids.first, let list = items[first]?.parentID, let tree = treeForTab(first),
              let move = TabTreeEdits.move(ids, to: drop, in: tree) else { return }
        items[list]?.children = move.order
        for root in move.roots { setTreeParent(move.parent, for: root) }
        if let parent = move.parent { updateWindow(w) { $0.collapsedTreeTabs.remove(parent) } }
        touch()
    }

    func treeCloseTargets(_ ids: [UUID], window w: UUID) -> [UUID] {
        guard settings.treeTabsEnabled else { return ids }
        let collapsed = window(w).collapsedTreeTabs
        var seen = Set<UUID>(), result: [UUID] = []
        for id in ids where seen.insert(id).inserted {
            result.append(id)
            if collapsed.contains(id), let tree = treeForTab(id) {
                for child in tree.branch(of: id).dropFirst() where seen.insert(child).inserted { result.append(child) }
            }
        }
        return result
    }
}
