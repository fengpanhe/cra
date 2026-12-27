import AppKit
import CraCore

// MARK: - Tab row Tree Tabs presentation

extension TabRowView {
    var hasTreeBranch: Bool { (model?.tree?.descendantCount ?? 0) > 0 }
    var isCollapsedTreeBranch: Bool { model?.tree?.isCollapsed == true && hasTreeBranch }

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
        let count = m.tree?.descendantCount ?? 0
        if count > 0 {
            let overlay = treeDisclosure ?? {
                let view = TabTreeDisclosureOverlay(colors: colors) { [weak self] in
                    guard let self, let id = self.model?.id, let list = self.list else { return }
                    list.store.toggleTreeBranch(id, window: list.ui.windowID)
                }
                addSubview(view)
                treeDisclosure = view
                return view
            }()
            let closed = m.tree?.isCollapsed == true
            overlay.apply(collapsed: closed, count: count, colors: colors,
                          animated: isHovered && model?.tree != nil && !ReduceMotion.isOn)
            overlay.isHidden = false
        } else {
            treeDisclosure?.setPointerOver(false)
            treeDisclosure?.isHidden = true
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
        let collapsed = isCollapsedTreeBranch
        // Collapsed branches keep the site favicon behind the translucent '>' overlay;
        // expanded branches swap the favicon for '⌄' on hover.
        favicon.isHidden = branch && !collapsed && isHovered
        if branch {
            treeDisclosure?.setRowHovered(isHovered)
            if !isHovered { treeDisclosure?.setPointerOver(false) }
        }
    }

    func treeIndentOffset(start: CGFloat) -> CGFloat {
        guard let m = model, let row = m.tree, row.depth > 0, m.treeIndent > 0 else { return 0 }
        let maxOffset = max(0, bounds.width - start - TabTreeMetrics.maxContentReserve)
        return min(CGFloat(row.depth) * m.treeIndent, maxOffset)
    }

    func layoutTree(start: CGFloat, faviconFrame: NSRect) {
        guard let m = model else { return }
        if hasTreeBranch {
            treeDisclosure?.frame = faviconFrame.insetBy(dx: -1, dy: -1)
        }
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
        treeDisclosure?.setPointerOver(isHovered && isOnTreeDisclosure(point, faviconFrame: faviconFrame))
    }

    func handleTreeDisclosureClick(_ event: NSEvent, at point: NSPoint, faviconFrame: NSRect) -> Bool {
        guard let m = model, let list, isOnTreeDisclosure(point, faviconFrame: faviconFrame),
              event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty else { return false }
        list.store.toggleTreeBranch(m.id, window: list.ui.windowID)
        return true
    }
}

// MARK: - Favicon disclosure overlay

/// Renders the favicon-overlaid disclosure control:
/// - Collapsed: always shows a translucent backdrop with '>' and a bottom-right descendant count badge.
/// - Expanded: shows '⌄' only while the row is hovered.
final class TabTreeDisclosureOverlay: NSView {
    private let backdrop = NSView()
    private let arrow: SidebarGlyphButton
    private let badge = NSView()
    private let countLabel = NSTextField.sidebarLabel(size: TabTreeMetrics.collapsedCountFontSize, weight: .semibold)
    private var colors: SidebarColors
    private var collapsed = false
    private var count = 0
    private var rowHovered = false
    private var pointerOver = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(colors: SidebarColors, action: @escaping () -> Void) {
        self.colors = colors
        self.arrow = SidebarGlyphButton(symbol: "chevron.right", size: CraMetrics.favicon + 2, iconSize: 10,
                                        help: "", colors: colors, action: action)
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = TabTreeMetrics.collapsedBackdropCorner
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.actions = ["backgroundColor": NSNull()]
        addSubview(backdrop)

        arrow.passesPointerEvents = true
        addSubview(arrow)

        badge.wantsLayer = true
        badge.layer?.cornerRadius = TabTreeMetrics.collapsedCountCorner
        badge.layer?.cornerCurve = .continuous
        badge.layer?.actions = ["backgroundColor": NSNull()]
        countLabel.alignment = .center
        badge.addSubview(countLabel)
        addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(collapsed: Bool, count: Int, colors: SidebarColors, animated: Bool) {
        self.collapsed = collapsed
        self.count = count
        self.colors = colors
        let help = collapsed ? L10n.tr("Expand Branch") : L10n.tr("Collapse Branch")
        arrow.colors = colors
        arrow.setSymbol(collapsed ? "chevron.right" : "chevron.down", iconSize: 10, help: help, animated: animated)
        arrow.exposeAsButton(help)
        if collapsed {
            countLabel.stringValue = TabTreeMetrics.badgeText(for: count)
            countLabel.sizeToFit()
        }
        refreshAppearance()
        needsLayout = true
    }

    func setRowHovered(_ hovered: Bool) {
        guard hovered != rowHovered else { return }
        rowHovered = hovered
        refreshAppearance()
    }

    func setPointerOver(_ over: Bool) {
        guard over != pointerOver else { return }
        pointerOver = over
        refreshAppearance()
    }

    private func refreshAppearance() {
        let base: NSColor = colors.isDark ? .black : .white
        backdrop.isHidden = !collapsed
        if collapsed {
            let alpha = pointerOver ? TabTreeMetrics.collapsedBackdropHoverAlpha : TabTreeMetrics.collapsedBackdropAlpha
            backdrop.layer?.backgroundColor = base.withAlphaComponent(alpha).cgColor
        }
        arrow.tint = collapsed ? colors.textPrimary : nil
        arrow.highlighted = !collapsed && pointerOver
        arrow.showGlyph(collapsed || rowHovered)

        let showBadge = collapsed && count > 0
        badge.isHidden = !showBadge
        if showBadge {
            badge.layer?.backgroundColor = base.withAlphaComponent(TabTreeMetrics.collapsedCountBackdropAlpha).cgColor
            countLabel.textColor = colors.textPrimary
        }
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        if collapsed {
            arrow.frame = bounds.offsetBy(dx: -1.5, dy: -1)
        } else {
            arrow.frame = bounds
        }
        guard !badge.isHidden else { return }
        let textSize = countLabel.frame.size
        let padX: CGFloat = 1
        let badgeH = max(10, ceil(textSize.height))
        let badgeW = max(badgeH, ceil(textSize.width) + padX * 2)
        let overhangX = min(4, max(2, (badgeW - 8) / 2 + 2))
        badge.frame = NSRect(x: bounds.width - badgeW + overhangX,
                             y: bounds.height - badgeH + 2,
                             width: badgeW, height: badgeH)
        countLabel.frame = NSRect(x: (badgeW - textSize.width) / 2,
                                  y: (badgeH - textSize.height) / 2,
                                  width: textSize.width, height: textSize.height)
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
    var plan = TabTreeGuideLayout.empty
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
