// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI
import MRCore

struct SidebarView: View {
    @Environment(DocumentStore.self) private var store
    @Environment(ConnectionTree.self) private var tree
    @Environment(Preferences.self) private var prefs
    @Environment(SessionManager.self) private var sessions

    var body: some View {
        @Bindable var tree = tree
        let showProtocol = prefs.showProtocol
        let connected = sessions.connectedNodeIDs
        List(selection: $tree.selection) {
            ForEach(tree.rows) { row in
                TreeRowView(row: row, showProtocol: showProtocol, isConnected: connected.contains(row.id))
                    .equatable()
                    .tag(row.id)
                    .draggable(row.id)
                    .dropDestination(for: String.self) { items, _ in
                        guard let dragged = items.first else { return false }
                        return tree.drop(dragged, on: row.id)
                    }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $tree.search, placement: .sidebar, prompt: L("Sidebar.Search"))
        .contextMenu(forSelectionType: String.self) { ids in
            contextMenu(for: ids.first)
        } primaryAction: { ids in
            guard let id = ids.first, let node = store.node(id: id) else { return }
            tree.selection = id
            if node.isContainer { tree.toggle(id) } else { sessions.connect(node) }
        }
        .onDeleteCommand { tree.deleteSelected() }
        .overlay {
            if tree.rows.isEmpty {
                if tree.search.isEmpty {
                    ContentUnavailableView {
                        Label(L("Sidebar.Empty"), systemImage: "server.rack")
                    } actions: {
                        Button(L("Menu.NewConnection")) { tree.addConnection() }
                    }
                } else {
                    ContentUnavailableView.search(text: tree.search)
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for id: String?) -> some View {
        if let id, let node = store.node(id: id) {
            if !node.isContainer {
                Button(L("Detail.Connect")) { sessions.connect(node) }
                    .disabled(node.kind == .unsupported)
                if node.kind == .ssh {
                    Button(L("Session.OpenSFTP")) { sessions.openSFTP(node) }
                }
                if node.wakeMACBytes != nil {
                    Button(L("Wake.Menu")) { sessions.wake(node) }
                }
                if !prefs.externalTools.isEmpty {
                    Menu(L("Tools.Menu")) {
                        ForEach(prefs.externalTools) { tool in
                            Button(tool.name) { sessions.run(tool, on: node) }
                        }
                    }
                }
                Divider()
            }
            Button(L("Menu.Edit")) { tree.selection = id; tree.editSelected() }
            Button(L("Menu.Duplicate")) { tree.selection = id; tree.duplicateSelected() }
            if node.parent != nil {
                Button(L("Menu.MoveToTop")) { tree.selection = id; tree.moveSelectedToTopLevel() }
            }
            Divider()
            if !node.isContainer {
                Button(L("Detail.CopyHost")) { Clipboard.copy(node.hostname) }
                    .disabled(node.hostname.isEmpty)
                Button(L("Detail.CopyUser")) { Clipboard.copy(node.username) }
                    .disabled(node.username.isEmpty)
                Button(L("Detail.CopyPassword")) { Clipboard.copy(store.password(for: node)) }
                    .disabled(node.encryptedPassword.isEmpty || store.lockedURL != nil)
                Divider()
            }
            Button(L("Menu.NewConnection")) { tree.selection = id; tree.addConnection() }
            Button(L("Menu.NewFolder")) { tree.selection = id; tree.addFolder() }
            Divider()
            Button(L("Common.Delete"), role: .destructive) { tree.selection = id; tree.deleteSelected() }
        } else {
            Button(L("Menu.NewConnection")) { tree.selection = nil; tree.addConnection() }
            Button(L("Menu.NewFolder")) { tree.selection = nil; tree.addFolder() }
        }
    }
}

/// One row of the tree. Equatable on its value snapshot, so a change elsewhere in the tree
/// does not redraw it.
struct TreeRowView: View, Equatable {
    let row: TreeRow
    let showProtocol: Bool
    let isConnected: Bool
    @Environment(ConnectionTree.self) private var tree

    static func == (a: TreeRowView, b: TreeRowView) -> Bool {
        a.row == b.row && a.showProtocol == b.showProtocol && a.isConnected == b.isConnected
    }

    var body: some View {
        HStack(spacing: 4) {
            if row.isContainer {
                Button { tree.toggle(row.id) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(row.hasChildren ? 1 : 0.25)
            } else {
                Color.clear.frame(width: 14, height: 14)
            }
            NodeIcon(isContainer: row.isContainer, icon: row.icon, kind: row.kind)
                .frame(width: 16, height: 16)
                .overlay(alignment: .bottomTrailing) {
                    if isConnected {
                        Circle().fill(Color.green)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1))
                    }
                }
            Text(row.name)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if showProtocol && !row.isContainer {
                Text(row.protocolType)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .opacity(!row.isContainer && row.kind == .unsupported ? 0.55 : 1)
        .help(row.hostname)
    }
}

struct NodeIcon: View {
    let isContainer: Bool
    let icon: String
    let kind: ConnectionKind

    var body: some View {
        if isContainer {
            Image(systemName: "folder.fill")
                .resizable().scaledToFit()
                .foregroundStyle(Color.accentColor)
        } else if let img = IconLibrary.image(icon) {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
        } else {
            Image(systemName: kind == .rdp ? "display" : "terminal")
                .resizable().scaledToFit()
                .foregroundStyle(.secondary)
        }
    }
}
