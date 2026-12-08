// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import Foundation
import Observation
import MRCore

/// One visible line of the sidebar. A value snapshot of the node, so SwiftUI can tell
/// cheaply whether a row actually changed and redraw only that row.
struct TreeRow: Identifiable, Equatable {
    let id: String
    let depth: Int
    let name: String
    let isContainer: Bool
    let isExpanded: Bool
    let hasChildren: Bool
    let icon: String
    let protocolType: String
    let hostname: String
    let kind: ConnectionKind
}

/// Sidebar state: which folders are open, the search text, the selection, and the list of
/// visible rows. The rows are cached and rebuilt only when the tree, the open folders or
/// the search change — not on every redraw of the window.
@Observable
@MainActor
final class ConnectionTree {
    let store: DocumentStore

    var expanded: Set<String> = [] { didSet { saveExpanded() } }
    var search = ""
    var selection: String?

    /// Node being edited in the editor sheet.
    var editing: EditRequest?

    struct EditRequest: Identifiable { let id: String }

    /// The "Change Master Password" sheet is up.
    var showChangeMaster = false

    @ObservationIgnored private var cacheKey: CacheKey?
    @ObservationIgnored private var cachedRows: [TreeRow] = []

    private struct CacheKey: Equatable {
        let revision: Int
        let expanded: Set<String>
        let query: String
    }

    init(store: DocumentStore) {
        self.store = store
        store.addDocumentObserver { [weak self] event in
            if event == .changed { self?.documentChanged() }
        }
    }

    var selectedNode: MRNGNode? { store.node(id: selection) }

    // MARK: - Rows

    var rows: [TreeRow] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        // Reading these registers the dependencies; the cache itself is not observed.
        let key = CacheKey(revision: store.revision, expanded: expanded, query: query)
        if key != cacheKey {
            cachedRows = buildRows(query: query)
            cacheKey = key
        }
        return cachedRows
    }

    private func buildRows(query: String) -> [TreeRow] {
        guard let roots = store.doc?.roots else { return [] }
        var out: [TreeRow] = []

        func row(_ n: MRNGNode, _ depth: Int, expanded isOpen: Bool) -> TreeRow {
            TreeRow(id: n.id, depth: depth, name: n.name, isContainer: n.isContainer,
                    isExpanded: isOpen, hasChildren: !n.children.isEmpty, icon: n.icon,
                    protocolType: n.isContainer ? "" : n.protocolType, hostname: n.hostname, kind: n.kind)
        }

        if query.isEmpty {
            func walk(_ n: MRNGNode, _ depth: Int) {
                let isOpen = n.isContainer && expanded.contains(n.id)
                out.append(row(n, depth, expanded: isOpen))
                if isOpen { for c in n.children { walk(c, depth + 1) } }
            }
            roots.forEach { walk($0, 0) }
            return out
        }

        // Search: matching nodes plus their folders; a matching folder brings its whole
        // subtree. Everything shown expanded.
        func matches(_ n: MRNGNode) -> Bool {
            n.name.lowercased().contains(query)
                || n.hostname.lowercased().contains(query)
                || n.descr.lowercased().contains(query)
                || (!n.isContainer && n.protocolType.lowercased().contains(query))
        }
        var keep = Set<String>()
        @discardableResult
        func mark(_ n: MRNGNode, inherited: Bool) -> Bool {
            let hit = inherited || matches(n)
            var childHit = false
            for c in n.children where mark(c, inherited: hit) { childHit = true }
            if hit || childHit { keep.insert(n.id); return true }
            return false
        }
        roots.forEach { mark($0, inherited: false) }

        func emit(_ n: MRNGNode, _ depth: Int) {
            guard keep.contains(n.id) else { return }
            out.append(row(n, depth, expanded: n.isContainer))
            for c in n.children { emit(c, depth + 1) }
        }
        roots.forEach { emit($0, 0) }
        return out
    }

    // MARK: - Expansion

    func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        if let node = store.node(id: id) { store.setExpandedAttribute(node, expanded.contains(id)) }
    }

    func expandAll() {
        expanded = Set(store.doc?.allNodes().filter(\.isContainer).map(\.id) ?? [])
    }

    func collapseAll() { expanded = [] }

    /// Open every folder above `node`, select it, and clear a search that would hide it.
    func reveal(_ node: MRNGNode) {
        if !search.isEmpty { search = "" }
        var p = node.parent
        var add = expanded
        while let cur = p { add.insert(cur.id); p = cur.parent }
        if add != expanded { expanded = add }
        selection = node.id
    }

    // MARK: - Actions

    func addConnection() {
        guard let node = store.addConnection(into: store.container(for: selectedNode)) else { return }
        reveal(node)
        editing = EditRequest(id: node.id)
    }

    func addFolder() {
        guard let node = store.addFolder(into: store.container(for: selectedNode)) else { return }
        reveal(node)
        editing = EditRequest(id: node.id)
    }

    func editSelected() {
        guard let id = selection else { return }
        editing = EditRequest(id: id)
    }

    func duplicateSelected() {
        guard let node = selectedNode, let copy = store.duplicate(node) else { return }
        reveal(copy)
    }

    func deleteSelected() {
        guard let node = selectedNode else { return }
        let body = node.isContainer ? L("Delete.FolderBody", node.children.count) : L("Delete.ConnectionBody")
        guard Alerts.confirm(L("Delete.Title", node.name), body, destructiveButton: L("Common.Delete")) else { return }
        // Select a neighbour so the keyboard keeps working after the row disappears.
        let list = rows
        if let i = list.firstIndex(where: { $0.id == node.id }) {
            selection = i > 0 ? list[i - 1].id : nil
        }
        store.delete(node)
    }

    /// Drag and drop: onto a folder moves into it, onto a connection moves before it.
    func drop(_ draggedID: String, on targetID: String) -> Bool {
        guard draggedID != targetID, let dragged = store.node(id: draggedID),
              let target = store.node(id: targetID) else { return false }
        if target.isContainer {
            guard store.move(dragged, into: target) else { return false }
            if !expanded.contains(target.id) { expanded.insert(target.id) }
        } else {
            if dragged.isContainer, target.isDescendant(of: dragged) { return false }
            store.move(dragged, before: target)
        }
        selection = dragged.id
        return true
    }

    func moveSelectedToTopLevel() {
        guard let node = selectedNode, node.parent != nil else { return }
        store.move(node, into: nil)
        reveal(node)
    }

    // MARK: - Persistence of open folders (per file)

    private var expandedKey: String? { store.fileURL.map { "expanded:" + $0.path } }

    private func saveExpanded() {
        guard let key = expandedKey else { return }
        UserDefaults.standard.set(Array(expanded), forKey: key)
    }

    private func documentChanged() {
        selection = nil
        search = ""
        editing = nil
        guard let doc = store.doc else {
            expanded = []
            return
        }
        if let key = expandedKey, let saved = UserDefaults.standard.array(forKey: key) as? [String] {
            expanded = Set(saved)
        } else {
            expanded = Set(doc.allNodes().filter { $0.isContainer && $0.expanded }.map(\.id))
        }
    }
}
