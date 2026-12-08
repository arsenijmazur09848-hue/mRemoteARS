// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI
import MRCore

/// Right-hand side: the session tabs, or — with none open — the selected connection.
struct DetailView: View {
    @Environment(DocumentStore.self) private var store
    @Environment(ConnectionTree.self) private var tree
    @Environment(SessionManager.self) private var sessions

    var body: some View {
        // Depend on the revision so an edit in the sheet shows up here at once.
        let _ = store.revision
        if !sessions.tabs.isEmpty {
            WorkspaceView()
        } else if let node = tree.selectedNode {
            NodeDetail(node: node)
        } else {
            ContentUnavailableView(L("Detail.NothingSelected"), systemImage: "network",
                                   description: Text(L("Detail.NothingSelectedHint")))
        }
    }
}

private struct NodeDetail: View {
    @Environment(DocumentStore.self) private var store
    @Environment(ConnectionTree.self) private var tree
    @Environment(SessionManager.self) private var sessions
    let node: MRNGNode

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if node.isContainer { folderInfo } else { connectionInfo }
                HStack {
                    if !node.isContainer {
                        Button(L("Detail.Connect")) { sessions.connect(node) }
                            .keyboardShortcut(.defaultAction)
                            .disabled(node.kind == .unsupported)
                        if node.kind == .ssh {
                            Button(L("Session.OpenSFTP")) { sessions.openSFTP(node) }
                        }
                    }
                    Button(L("Menu.Edit")) { tree.editSelected() }
                }
                .controlSize(.large)
                Spacer(minLength: 0)
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 14) {
            NodeIcon(isContainer: node.isContainer, icon: node.icon, kind: node.kind)
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                let path = node.folderPath
                if !path.isEmpty {
                    Text(path.joined(separator: " › ")).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var folderInfo: some View {
        let all = allDescendants(node)
        let connections = all.filter { !$0.isContainer }.count
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            infoRow(L("Detail.Connections"), "\(connections)")
            infoRow(L("Detail.Folders"), "\(all.count - connections)")
            if !node.descr.isEmpty { infoRow(L("Editor.Description"), node.descr) }
        }
    }

    private var connectionInfo: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            infoRow(L("Editor.Protocol"), node.kind == .unsupported
                    ? L("Detail.Unsupported", node.protocolType) : node.protocolType)
            infoRow(L("Editor.Host"), node.hostname, copy: true)
            infoRow(L("Editor.Port"), "\(node.port)")
            infoRow(L("Editor.Username"), node.username, copy: true)
            if !node.domain.isEmpty { infoRow(L("Editor.Domain"), node.domain) }
            GridRow {
                Text(L("Editor.Password")).foregroundStyle(.secondary)
                if node.encryptedPassword.isEmpty {
                    Text("—").foregroundStyle(.tertiary)
                } else if store.lockedURL != nil {
                    Text(L("Detail.Locked")).foregroundStyle(.tertiary)
                } else {
                    HStack {
                        Text("••••••••")
                        Button { Clipboard.copy(store.password(for: node)) } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help(L("Detail.CopyPassword"))
                    }
                }
            }
            if node.kind == .ssh, let jump = store.node(id: node.jumpConnectionID) {
                infoRow(L("Editor.JumpHost"), jump.name)
            }
            if !node.descr.isEmpty { infoRow(L("Editor.Description"), node.descr) }
        }
    }

    @ViewBuilder
    private func infoRow(_ label: String, _ value: String, copy: Bool = false) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            HStack {
                Text(value.isEmpty ? "—" : value)
                    .textSelection(.enabled)
                    .foregroundStyle(value.isEmpty ? .tertiary : .primary)
                if copy && !value.isEmpty {
                    Button { Clipboard.copy(value) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless)
                        .help(L("Detail.Copy"))
                }
            }
        }
    }

    private func allDescendants(_ n: MRNGNode) -> [MRNGNode] {
        n.children.flatMap { [$0] + allDescendants($0) }
    }
}
