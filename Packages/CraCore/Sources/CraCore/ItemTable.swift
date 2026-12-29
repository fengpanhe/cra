import Foundation
import Observation

/// One sidebar item's change counter. A view that read the item depends on this, not on
/// every item.
@MainActor @Observable
public final class ItemSignal {
    public var version = 0

    public init() {}
}

/// The sidebar's items, observed one by one. As a single `[UUID: SidebarItem]` property, any
/// write (a tab switch marks the tab active, a page reports its title) re-rendered every list
/// and row in every space. Now a view re-renders when an item it read changed; a walk over
/// all items (`all`, `values`) still depends on every change.
@MainActor @Observable
public final class ItemTable {
    @ObservationIgnored private var storage: [UUID: SidebarItem] = [:]
    @ObservationIgnored private var signals: [UUID: ItemSignal] = [:]
    /// Bumped on every change: what a walk over all items observes.
    private var version = 0
    /// Bumped on every change too, read without observing: the same count means the same items, so
    /// sync encodes the sidebar again only after a change (#615).
    @ObservationIgnored public private(set) var changeCount = 0
    @ObservationIgnored private var tabs = 0
    /// Empty tab groups (`isTabGroup && children.isEmpty`), kept as items change so
    /// `SidebarStore.pruneEmptyGroups()` avoids scanning every space's Today list on each `touch()`.
    @ObservationIgnored public private(set) var emptyTabGroupIDs: Set<UUID> = []

    // Title, favicon and activity writes leave the tree index reusable.
    @ObservationIgnored private var treeIndexes: [UUID: TabTreeIndex] = [:]
    @ObservationIgnored private(set) var treeBuildCount = 0
    @ObservationIgnored public private(set) var treeChildren: [UUID: Set<UUID>] = [:]
    @ObservationIgnored private var changedLists: Set<UUID> = []
    @ObservationIgnored private var treeWindowSignals: [UUID: ItemSignal] = [:]

    public func observeTreeWindow(_ id: UUID) {
        if treeWindowSignals[id] == nil { treeWindowSignals[id] = ItemSignal() }
        _ = treeWindowSignals[id]?.version
    }

    public func notifyTreeWindow(_ id: UUID) {
        treeWindowSignals[id]?.version &+= 1
    }

    public func forgetTreeWindow(_ id: UUID) {
        treeWindowSignals[id] = nil
    }

    /// For structural walks such as Tidy eligibility. A tab changing kind or
    /// parent invalidates its parent signal. A title or activity change does not.
    public func isTab(_ id: UUID) -> Bool {
        if let item = storage[id], item.isTab, let parent = item.parentID {
            observe(parent)
            return true
        }
        return self[id]?.isTab == true
    }

    /// A caller depends on the container signal, never on every tab title in it.
    public func treeIndex(in id: UUID, infer: Bool = false) -> TabTreeIndex? {
        observe(id)
        guard let list = storage[id] else { return nil }
        if !infer, let cached = treeIndexes[id] { return cached }
        treeBuildCount &+= 1
        let index = TabTreeIndex(list, infer: infer) { storage[$0] }
        if !infer { treeIndexes[id] = index }
        return index
    }

    /// Normalize only the edges of this container. Writing a corrected parent
    /// invalidates the cache, but the index already describes those exact edges.
    public func repairTree(in id: UUID, eligible: Bool, infer: Bool, invalid: inout Set<UUID>) {
        guard let list = storage[id], !list.isTab else { return }
        let tree = eligible ? treeIndex(in: id, infer: infer) : nil
        for child in list.children {
            guard var entry = storage[child], entry.parentID == id, var tab = entry.tab else { continue }
            let row = tree?.rows[child]
            if tab.treeParentID != row?.parentID {
                tab.treeParentID = row?.parentID
                entry.data = .tab(tab)
                self[child] = entry
            }
            if (row?.descendantCount ?? 0) == 0 { invalid.insert(child) }
        }
        treeIndexes[id] = tree
        changedLists.remove(id)
    }

    public func takeChangedLists() -> Set<UUID> {
        defer { changedLists = [] }
        return changedLists
    }

    public init() {}

    public subscript(id: UUID) -> SidebarItem? {
        get {
            observe(id)
            return storage[id]
        }
        set {
            let old = storage[id]
            guard old != newValue else { return }
            if old?.children != newValue?.children || old?.parentID != newValue?.parentID ||
                old?.isTabGroup != newValue?.isTabGroup || old?.isFolder != newValue?.isFolder ||
                old?.isLiveFolder != newValue?.isLiveFolder {
                treeIndexes[id] = nil
                if old?.isTab != true || newValue?.isTab != true { changedLists.insert(id) }
            }
            if old?.parentID != newValue?.parentID || old?.isTab != newValue?.isTab ||
                old?.tab?.treeParentID != newValue?.tab?.treeParentID {
                for parent in Set([old?.parentID, newValue?.parentID].compactMap({ $0 })) {
                    treeIndexes[parent] = nil
                    changedLists.insert(parent)
                    signals[parent]?.version &+= 1
                }
            }
            if old?.tab?.treeParentID != newValue?.tab?.treeParentID {
                if let p = old?.tab?.treeParentID {
                    treeChildren[p]?.remove(id)
                    if treeChildren[p]?.isEmpty == true { treeChildren[p] = nil }
                }
                if let p = newValue?.tab?.treeParentID { treeChildren[p, default: []].insert(id) }
            }
            storage[id] = newValue
            tabs += (newValue?.isTab == true ? 1 : 0) - (old?.isTab == true ? 1 : 0)
            let wasEmptyGroup = old.map { $0.isTabGroup && $0.children.isEmpty } ?? false
            let isEmptyGroup = newValue.map { $0.isTabGroup && $0.children.isEmpty } ?? false
            if wasEmptyGroup != isEmptyGroup {
                if isEmptyGroup { emptyTabGroupIDs.insert(id) } else { emptyTabGroupIDs.remove(id) }
            }
            notify(id)
            // Its readers were told and read it again if they still show it, which makes a new one. Kept, there was one
            // for every tab, folder and group of the session.
            if newValue == nil { signals[id] = nil }
        }
    }

    /// Change counters held, for tests.
    @ObservationIgnored public var signalCount: Int { signals.count }

    /// How many items are tabs, kept as items change: the performance recorder reads it every
    /// five seconds, and counting 2,600 items there cost 2–6 ms of the main thread (GitHub #214).
    public var tabCount: Int {
        _ = version
        return tabs
    }

    public var all: [UUID: SidebarItem] {
        _ = version
        return storage
    }

    public var values: Dictionary<UUID, SidebarItem>.Values { all.values }

    /// Depend on `id` without reading it (state kept elsewhere, keyed by the item: expansion,
    /// selection).
    public func observe(_ id: UUID) { _ = signal(id).version }

    /// What reads `id` is out of date.
    public func notify(_ id: UUID) {
        signal(id).version &+= 1
        version &+= 1
        changeCount &+= 1
    }

    private func signal(_ id: UUID) -> ItemSignal {
        if let s = signals[id] { return s }
        let s = ItemSignal()
        signals[id] = s
        return s
    }
}
