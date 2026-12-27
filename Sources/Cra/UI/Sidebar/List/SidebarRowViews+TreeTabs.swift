import AppKit
import CraCore

// MARK: - Tab row Tree Tabs presentation

extension TabRowView {
    var hasTreeBranch: Bool { (model?.tree?.descendantCount ?? 0) > 0 }

    func clearTreeObservation() {
        treeItemObservation = nil
        treeObservedID = nil
    }

    func observeTreeItem(_ id: UUID, onChange: @escaping @MainActor () -> Void) {
        let rearm = treeObservedID != id
        treeObservedID = id
        let gate = treeItemObservation ?? {
            let g = ObservationGate()
            treeItemObservation = g
            return g
        }()
        gate.track({ [weak self] in self?.list?.store.items.observe(id) }, rearm: rearm, onChange: onChange)
    }

    func applyTree(_ m: TabRowModel) {
        let branch = (m.tree?.descendantCount ?? 0) > 0
        if branch {
            let arrow = treeArrow ?? {
                let button = SidebarGlyphButton(symbol: "chevron.right", size: CraMetrics.favicon, iconSize: 10,
                                                help: "", colors: colors) { [weak self] in
                    guard let self, let id = self.model?.id, let list = self.list else { return }
                    list.store.toggleTreeBranch(id, window: list.ui.windowID)
                }
                button.passesPointerEvents = true
                addSubview(button)
                treeArrow = button
                return button
            }()
            let closed = m.tree?.isCollapsed == true
            let help = closed ? L10n.tr("Expand Branch") : L10n.tr("Collapse Branch")
            arrow.colors = colors
            arrow.setSymbol(closed ? "chevron.right" : "chevron.down", iconSize: 10, help: help,
                            animated: isHovered && model?.tree != nil && !ReduceMotion.isOn)
            arrow.exposeAsButton(help)
            arrow.isHidden = false
        } else {
            treeArrow?.highlighted = false
            treeArrow?.isHidden = true
        }
        if let row = m.tree, row.depth > 0, m.treeIndent > 0 {
            let view = treeGuides ?? {
                let g = TabTreeGuides()
                addSubview(g)
                treeGuides = g
                return g
            }()
            view.isHidden = false
            view.ink = colors.separator
            view.needsDisplay = true
        } else {
            treeGuides?.isHidden = true
        }
        needsLayout = true
    }

    func refreshTreeIcon(favicon: NSView) {
        let branch = hasTreeBranch
        favicon.isHidden = branch && isHovered
        if branch {
            treeArrow?.showGlyph(isHovered)
            if !isHovered { treeArrow?.highlighted = false }
        }
    }

    func treeCountAccessory(for m: TabRowModel) -> NSView? {
        guard let row = m.tree, row.isCollapsed, row.descendantCount > 0, !m.editing else { return nil }
        let label = treeCount ?? {
            let field = NSTextField.sidebarLabel(size: 11, weight: .medium)
            treeCount = field
            return field
        }()
        label.stringValue = TabTreeMetrics.collapsedBadgePrefix + String(row.descendantCount)
        label.textColor = colors.textSecondary
        label.sizeToFit()
        return label
    }

    func treeRestingControl() -> TabRowTrailing.Control? {
        guard let m = model, let label = treeCountAccessory(for: m) else { return nil }
        return TabRowTrailing.Control(width: label.frame.width, slot: label.frame.width)
    }

    func treeIndentOffset(start: CGFloat) -> CGFloat {
        guard let m = model, let row = m.tree, row.depth > 0, m.treeIndent > 0 else { return 0 }
        let maxOffset = max(0, bounds.width - start - TabTreeMetrics.maxContentReserve)
        return min(CGFloat(row.depth) * m.treeIndent, maxOffset)
    }

    func layoutTree(start: CGFloat, faviconFrame: NSRect) {
        guard let m = model else { return }
        if hasTreeBranch { treeArrow?.frame = faviconFrame }
        guard let guides = treeGuides, !guides.isHidden, let row = m.tree else { return }
        let maxOffset = max(0, bounds.width - start - TabTreeMetrics.maxContentReserve)
        let plan = TabTreeGuideLayout.compute(depth: row.depth, step: m.treeIndent, maxOffset: maxOffset,
                                              faviconWidth: CraMetrics.favicon, continuing: m.treeGuides)
        guides.frame = NSRect(x: start, y: 0, width: plan.width, height: bounds.height)
        guides.plan = plan
        guides.ink = colors.separator
        guides.needsDisplay = true
    }

    func isOnTreeDisclosure(_ point: NSPoint, faviconFrame: NSRect) -> Bool {
        guard hasTreeBranch, model?.editing != true else { return false }
        return faviconFrame.insetBy(dx: -3, dy: -3).contains(point)
    }

    func updateTreeDisclosureHover(at point: NSPoint, faviconFrame: NSRect) {
        guard hasTreeBranch else { return }
        treeArrow?.highlighted = isHovered && isOnTreeDisclosure(point, faviconFrame: faviconFrame)
    }

    func handleTreeDisclosureClick(_ event: NSEvent, at point: NSPoint, faviconFrame: NSRect) -> Bool {
        guard let m = model, let list, isOnTreeDisclosure(point, faviconFrame: faviconFrame),
              event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty else { return false }
        list.store.toggleTreeBranch(m.id, window: list.ui.windowID)
        return true
    }
}

// MARK: - Divider Tree Tabs button

extension DividerRowView {
    func layoutTreeFoldButton(visible: Bool) -> CGFloat {
        if visible {
            let button = foldTrees ?? {
                let b = SidebarGlyphButton(symbol: "arrow.up.and.down.text.horizontal", size: 18, iconSize: 11,
                                           help: L10n.tr("Collapse Other Branches"), colors: colors) { [weak self] in
                    guard let list = self?.list else { return }
                    list.store.collapseOtherTreeBranches(in: list.spaceID, window: list.ui.windowID)
                }
                addSubview(b)
                foldTrees = b
                return b
            }()
            button.isHidden = false
            button.colors = colors
            button.frame = NSRect(x: 14, y: (bounds.height - 18) / 2, width: 18, height: 18)
            return 38
        }
        foldTrees?.isHidden = true
        return 18
    }
}

// MARK: - Guide line view

/// Draws precomputed tree rails and elbow lines for a mounted row.
final class TabTreeGuides: NSView {
    var ink = NSColor.separatorColor
    var plan = TabTreeGuideLayout(offset: 0, width: 0, verticalXs: [], elbowX: nil, elbowEnd: 0, elbowContinues: false)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0 else { return }
        ink.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        for x in plan.verticalXs {
            let px = x + 0.5
            path.move(to: NSPoint(x: px, y: 0))
            path.line(to: NSPoint(x: px, y: bounds.height))
        }
        if let elbowX = plan.elbowX {
            let px = elbowX + 0.5
            if !plan.verticalXs.contains(elbowX) {
                path.move(to: NSPoint(x: px, y: 0))
                path.line(to: NSPoint(x: px, y: plan.elbowContinues ? bounds.height : bounds.midY))
            }
            if plan.elbowEnd > elbowX {
                path.move(to: NSPoint(x: px, y: bounds.midY))
                path.line(to: NSPoint(x: plan.elbowEnd, y: bounds.midY))
            }
        }
        path.stroke()
    }
}
