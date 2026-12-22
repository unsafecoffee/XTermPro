import Foundation

extension Desk {
    var terminalIDs: [UUID] { tabs.compactMap { $0.hasTerminal ? $0.id : nil } }

    /// A single strip is implicit, so that the ordinary, unsplit terminal
    /// keeps its original tab order, mount and file-transfer behavior.
    var dockSource: DockTree? {
        if let dock { return dock }
        let ids = terminalIDs
        guard let first = ids.first else { return nil }
        let current = selected.flatMap { ids.contains($0) ? $0 : nil } ?? first
        return .group(DockGroup(current, tabs: ids, id: first))
    }

    var showingDock: Bool {
        section == .terminal && dock != nil && active?.hasTerminal == true && (!showResults || results.isEmpty)
    }

    func tabPeers(for tab: Session) -> [Session] {
        guard showingDock, let group = dock?.containing(tab.id) else { return tabs }
        return group.tabs.compactMap { tabs[id: $0] }
    }

    private func reorderMembers(_ ids: [UUID]) {
        let lookup = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        let included = Set(ids)
        var iter = ids.compactMap { lookup[$0] }.makeIterator()
        let sorted = tabs.map { included.contains($0.id) ? (iter.next() ?? $0) : $0 }
        if !zip(sorted, tabs).allSatisfy({ $0 === $1 }) { tabs = sorted }
    }

    func installDock(_ tree: DockTree?, style: SplitStyle = .tiled) {
        freePanes = []
        paneFrames = [:]
        paneLayers = []
        if case .split = tree {
            dock = tree
            layout = style == .single ? .tiled : style
        } else {
            if case .group(let group) = tree { reorderMembers(group.tabs) }
            dock = nil
            paneZoom = nil
            layout = .single
        }
    }

    func arrangeDock(_ visible: [Session], style: SplitStyle, preferred: UUID? = nil) {
        let tree = DockTree.arranged(
            ids: terminalIDs, visible: visible.filter(\.hasTerminal).map(\.id),
            selected: preferred ?? selected, style: style, ratios: ratios)
        installDock(tree, style: style)
    }

    func restoreDock(_ tree: DockTree, selected: UUID?) {
        // Restoring into an existing window must not strand the tabs it already had.
        let restored = Set(tree.groups.flatMap(\.tabs))
        var result = tree
        for id in terminalIDs where !restored.contains(id) {
            result = result.adding(id, beside: selected)
        }
        installDock(result, style: layout)
    }

    @discardableResult
    func removeDocked(_ id: UUID, from tree: DockTree, moving: Bool) -> UUID? {
        guard let source = tree.containing(id) else { return nil }
        let next = tree.removing(id)
        let groups = next?.groups ?? []
        let same = groups.first { $0.id == source.id }
        if paneZoom == id { paneZoom = same?.active }
        installDock(next, style: layout)
        // On a transfer the destination takes focus. Keep the source window's
        // existing first-pane fallback when the entire source group went away.
        return same?.active ?? (moving ? groups.first?.active : tree.neighbor(of: source.id))
    }

    func enableDocking() {
        guard !store.isLocked, !freePanes.isEmpty else { return }
        rememberPanePositions()
        paneZoom = nil
        arrangeDock(freePanes.compactMap { tabs[id: $0] }, style: .tiled)
        active?.view.focus()
    }

    func commitDock(_ tree: DockTree, from tab: Session, reorder: Bool = false) {
        guard let source = tab.desk, source.studio === studio, !source.isClosing, !isClosing,
            !store.isLocked, source.tabs[id: tab.id] === tab, tab.hasTerminal, section == .terminal,
            paneFrames.isEmpty, tree.depth <= DockTree.maxDepth
        else { return }
        let all = tree.groups.flatMap(\.tabs)
        let expected = Set(terminalIDs).union([tab.id])
        guard Set(all) == expected, all.count == expected.count else { return }
        let prior = dock?.containing(tab.id)
        let reordered = reorder && prior != nil && source === self
        var result = tree
        if reordered, let prior {
            // Moving a background tab within its strip must not activate it.
            result = result.selecting(prior.active)
            if result == dock { return }
        }
        if source !== self {
            source.detach(tab, stop: false)
            attach(tab, includeInDock: false)
        } else {
            rememberPanePositions()
        }
        if !reordered { paneZoom = nil }
        installDock(result, style: reordered ? layout : .tiled)
        if reordered, let group = result.containing(tab.id) {
            reorderMembers(group.tabs)
            active?.view.focus()
        } else {
            select(tab)
        }
        checkSplitTargets()
    }

    func adjustDock(_ divider: DockLayout.Divider, by delta: CGFloat) {
        guard let dock, paneZoom == nil, !store.isLocked, !isClosing, section == .terminal,
            divider.canDrag, divider.offset(delta) != divider.position,
            let updated = dock.resizing(divider.id, ratio: divider.ratio(delta))
        else { return }
        rememberPanePositions()
        self.dock = updated
        active?.view.focus()
    }

    var splitTargetsVisible: Bool {
        guard scope == .split else { return true }
        let onScreen = Set(visible.map(\.id))
        return snapshot.items.allSatisfy { onScreen.contains($0.id) }
    }

    func checkSplitTargets() {
        if sync && !splitTargetsVisible {
            pauseSync(L("分屏目标已隐藏，已暂停同步。", "Sync paused because a split target is hidden."))
        }
    }
}
