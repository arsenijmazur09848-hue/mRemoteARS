// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRCore

/// Panels, tabs and the session on screen.
struct WorkspaceView: View {
    @Environment(SessionManager.self) private var sessions

    var body: some View {
        VStack(spacing: 0) {
            if !sessions.sessionFullScreen {
                if sessions.panels.count > 1 {
                    PanelBar()
                    Divider()
                }
                TabBar()
                Divider()
            }
            if let tab = sessions.selectedTab {
                SessionContent(tab: tab)
                    .id(tab.id)
            } else {
                Color.clear
            }
        }
    }
}

// MARK: - Panels

private struct PanelBar: View {
    @Environment(SessionManager.self) private var sessions

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(sessions.panels, id: \.self) { panel in
                    let selected = panel == sessions.selectedPanel
                    Button { sessions.selectPanel(panel) } label: {
                        HStack(spacing: 6) {
                            Text(panel).fontWeight(selected ? .semibold : .regular)
                            Text("\(sessions.tabs(in: panel).count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(selected ? Color.accentColor.opacity(0.22) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
        }
        .background(.bar)
    }
}

// MARK: - Tabs

private struct TabBar: View {
    @Environment(SessionManager.self) private var sessions

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(sessions.tabs(in: sessions.selectedPanel)) { tab in
                        TabItem(tab: tab, isSelected: tab.id == sessions.selectedTabID)
                            .id(tab.id)
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
            }
            .onChange(of: sessions.selectedTabID) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .background(.bar)
    }
}

private struct TabItem: View {
    @Environment(SessionManager.self) private var sessions
    @Environment(DocumentStore.self) private var store
    @Environment(ConnectionTree.self) private var tree
    @Environment(\.openWindow) private var openWindow
    let tab: SessionTab
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        // The revision makes the title follow a rename of the connection.
        let _ = store.revision
        let node = sessions.node(for: tab)
        HStack(spacing: 6) {
            NodeIcon(isContainer: false, icon: node?.icon ?? "", kind: node?.kind ?? .ssh)
                .frame(width: 14, height: 14)
                .opacity(tab.isEnded ? 0.4 : 1)
            Text(sessions.title(of: tab))
                .lineLimit(1)
                .italic(tab.isEnded)
                .foregroundStyle(tab.isEnded ? .secondary : .primary)
            Button { sessions.close(tab) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(hovering || isSelected ? 1 : 0.35)
            .help(L("Session.Close"))
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(maxWidth: 240)
        .background(isSelected ? Color.accentColor.opacity(0.22) : (hovering ? Color.primary.opacity(0.06) : .clear),
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { sessions.select(tab) }
        .draggable(tab.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let id = UUID(uuidString: raw) else { return false }
            sessions.move(id, before: tab)
            return true
        }
        .contextMenu {
            Button(L("Session.Detach")) {
                sessions.detach(tab)
                openWindow(id: "session", value: tab.id)
            }
            Divider()
            Button(L("Session.Reconnect")) { sessions.reconnect(tab) }
            Button(L("Session.Duplicate")) { sessions.duplicate(tab) }
            Button(L("Session.Rename")) { sessions.rename(tab) }
            Divider()
            if let node {
                if !tab.isTemporary {
                    Button(L("Session.Reveal")) { tree.reveal(node) }
                    Button(L("Menu.Edit")) { tree.reveal(node); tree.editSelected() }
                }
                if node.kind == .ssh && tab.kind == .ssh {
                    Button(L("Session.OpenSFTP")) { sessions.openSFTP(node) }
                }
                if tab.kind == .rdp {
                    Button(L("Session.CtrlAltDel")) { sessions.sendCtrlAltDel(tab) }
                }
                if tab.isTemporary || (!node.encryptedPassword.isEmpty && store.lockedURL == nil) {
                    Button(L("Detail.CopyPassword")) { sessions.copyPassword(tab) }
                }
                Divider()
            }
            Button(L("Session.Close")) { sessions.close(tab) }
        }
    }
}

// MARK: - Session content

struct SessionContent: View {
    @Environment(SessionManager.self) private var sessions
    @Environment(Preferences.self) private var prefs
    let tab: SessionTab

    var body: some View {
        // isEnded is read here on purpose: a reconnect swaps tab.terminal (not observed)
        // and flips isEnded, which brings this body back with the new terminal.
        let ended = tab.isEnded
        if let wake = tab.wake {
            WakingView(tab: tab, wake: wake)
        } else {
        switch tab.kind {
        case .ssh, .sftp, .tool:
            if let terminal = tab.terminal {
                let fontSize = prefs.terminalFontSize, theme = prefs.terminalTheme
                let scrollback = prefs.scrollbackLines, meta = prefs.optionAsMeta, copy = prefs.copyOnSelect
                SessionViewHost(content: terminal.view) {
                    terminal.apply(fontSize: fontSize, theme: theme, scrollback: scrollback,
                                   optionAsMeta: meta, copyOnSelect: copy)
                }
                .overlay(alignment: .top) {
                    if ended { EndedBanner(tab: tab) }
                }
            } else if ended {
                EndedBanner(tab: tab).frame(maxHeight: .infinity, alignment: .top)
            }
        case .rdp:
            if let rdp = tab.rdp {
                SessionViewHost(content: rdp.view)
                    .overlay(alignment: .top) {
                        if ended { EndedBanner(tab: tab) }
                    }
                    .overlay(alignment: .bottom) {
                        RemoteFilesBar(transfer: rdp.files)
                    }
            } else if ended {
                // Waking cancelled, or the password prompt dismissed: nothing to show yet.
                EndedBanner(tab: tab).frame(maxHeight: .infinity, alignment: .top)
            }
        }
        }
    }
}

/// Files copied in the Windows session: what they are, saving them, and the progress.
private struct RemoteFilesBar: View {
    let transfer: RemoteFileTransfer

    var body: some View {
        if !transfer.hidden, let offer = transfer.offer {
            HStack(spacing: 12) {
                content(offer)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .frame(maxWidth: 760)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(radius: 6, y: 2)
            .padding(12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func content(_ offer: RemoteFileTransfer.Offer) -> some View {
        switch transfer.phase {
        case .idle:
            Image(systemName: "doc.on.clipboard").font(.title3).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Files.Copied")).font(.callout.weight(.semibold))
                Text(summary(offer)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            // No Return shortcut: Return belongs to the Windows session under the bar.
            Button(L("Files.ToMacClipboard")) { transfer.copyToMacClipboard() }
                .help(L("Files.ToMacClipboardHelp"))
            Button(L("Files.SaveToDownloads")) { transfer.save(to: RemoteFileTransfer.downloadsFolder) }
            Button(L("Files.SaveTo")) { transfer.chooseFolderAndSave(window: NSApp.keyWindow) }
            closeButton
        case .running(let done, let total, let file, let index, let count):
            ProgressView(value: total.map { $0 > 0 ? min(1, Double(done) / Double($0)) : 1 } ?? nil)
                .progressViewStyle(.circular).controlSize(.small)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.isEmpty ? L("Files.Starting")
                     : L(transfer.mode == .clipboard ? "Files.Preparing" : "Files.Copying", file, index, count))
                    .font(.callout).lineLimit(1).truncationMode(.middle)
                if let total, total > 0 {
                    ProgressView(value: min(1, Double(done) / Double(total)))
                    Text(L("Files.Progress", bytes(done), bytes(total)))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text(bytes(done)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer(minLength: 8)
            Button(L("Common.Cancel")) { transfer.cancel() }
        case .finished(let folder, _, let count):
            Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
            if transfer.mode == .clipboard {
                Text(L("Files.ReadyToPaste")).font(.callout).lineLimit(1)
                Spacer(minLength: 8)
            } else {
                Text(L("Files.Saved", count, FileManager.default.displayName(atPath: folder.path)))
                    .font(.callout).lineLimit(1)
                Spacer(minLength: 8)
                Button(L("Files.ShowInFinder")) { transfer.reveal() }
            }
            closeButton
        case .failed(let message):
            Image(systemName: "exclamationmark.triangle.fill").font(.title3).foregroundStyle(.orange)
            Text(message).font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(L("Wake.Retry")) { transfer.retry() }
            closeButton
        case .cancelled:
            Image(systemName: "xmark.circle").font(.title3).foregroundStyle(.secondary)
            Text(L("Files.Cancelled")).font(.callout)
            Spacer(minLength: 8)
            Button(L("Wake.Retry")) { transfer.retry() }
            closeButton
        }
    }

    private var closeButton: some View {
        Button { transfer.dismiss() } label: { Image(systemName: "xmark") }
            .buttonStyle(.borderless)
            .help(L("Files.Hide"))
    }

    private func summary(_ offer: RemoteFileTransfer.Offer) -> String {
        let names = offer.files.compactMap { f -> String? in
            let parts = f.remotePath.split(whereSeparator: { $0 == "\\" || $0 == "/" })
            return parts.count == 1 ? String(parts[0]) : nil
        }
        let what = names.count == 1 ? names[0] : L("Files.Count", offer.fileCount)
        return offer.totalBytes.map { "\(what) · \(bytes($0))" } ?? what
    }

    private func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

/// Shown in a tab while its machine is being woken with Wake-on-LAN.
private struct WakingView: View {
    @Environment(SessionManager.self) private var sessions
    let tab: SessionTab
    let wake: SessionTab.WakeState

    var body: some View {
        VStack(spacing: 14) {
            switch wake.phase {
            case .checking, .waking:
                ProgressView().controlSize(.large)
                Text(L(wake.phase == .checking ? "Wake.Checking" : "Wake.Waking", sessions.title(of: tab)))
                    .font(.title3)
                TimelineView(.periodic(from: wake.started, by: 1)) { context in
                    Text(L("Wake.WaitingPort", wake.port, Int(context.date.timeIntervalSince(wake.started))))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Button(L("Wake.ConnectNow")) { sessions.connectNow(tab) }
                    Button(L("Common.Cancel")) { sessions.cancelWake(tab) }
                }
                .padding(.top, 6)
            case .failed(let message):
                Image(systemName: "powersleep").font(.system(size: 40)).foregroundStyle(.secondary)
                Text(L("Wake.FailedTitle")).font(.title3)
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
                HStack {
                    Button(L("Wake.Retry")) { sessions.reconnect(tab) }
                    Button(L("Wake.ConnectAnyway")) { sessions.connectNow(tab) }
                    Button(L("Session.Close")) { sessions.close(tab) }
                }
                .padding(.top, 6)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct EndedBanner: View {
    @Environment(SessionManager.self) private var sessions
    let tab: SessionTab

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bolt.horizontal.circle")
            Text(tab.exitCode.map { L("Session.EndedCode", Int($0)) } ?? L("Session.Ended"))
            Spacer()
            Button(L("Session.Reconnect")) { sessions.reconnect(tab) }
            Button(L("Session.Close")) { sessions.close(tab) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(10)
    }
}

/// Hosts a tab's terminal or desktop view. The view belongs to the tab, not to SwiftUI: it
/// is moved in here when the tab comes on screen and taken out (not destroyed) when it leaves.
struct SessionViewHost: NSViewRepresentable {
    let content: NSView
    /// Runs on every SwiftUI update, to apply settings that can change while open.
    var onUpdate: () -> Void = {}

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if content.superview !== container { attach(to: container) }
        onUpdate()
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        container.subviews.forEach { $0.removeFromSuperview() }
    }

    private func attach(to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        let view = content
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        // Focus it, unless the user is typing somewhere else (search field).
        DispatchQueue.main.async {
            guard let window = view.window, !(window.firstResponder is NSText) else { return }
            window.makeFirstResponder(view)
        }
    }
}

// MARK: - Separate session window

/// A tab in a window of its own. The session is the same object as in the tab bar — only
/// its view moved — so it keeps running through the move in either direction.
///
/// Closing the window ends the session, like closing its tab; "Back to Tab" returns it to
/// the main window instead.
struct SessionWindow: View {
    let tabID: UUID?
    @Environment(SessionManager.self) private var sessions
    @Environment(DocumentStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// The tab this window shows while it is detached; nil once it went back or closed
    /// (and for a window macOS restores at launch for a tab that no longer exists).
    private var tab: SessionTab? {
        guard let tabID, let t = sessions.tab(id: tabID), t.isDetached else { return nil }
        return t
    }

    var body: some View {
        // The revision keeps the title in step with a renamed connection.
        let _ = store.revision
        if let tab {
            SessionContent(tab: tab)
                .frame(minWidth: 480, minHeight: 320)
                .navigationTitle(sessions.title(of: tab))
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        if tab.kind == .rdp {
                            Button { sessions.sendCtrlAltDel(tab) } label: {
                                Label(L("Session.CtrlAltDel"), systemImage: "command")
                            }
                            .help(L("Session.CtrlAltDel"))
                        }
                        Button { sessions.reconnect(tab) } label: {
                            Label(L("Session.Reconnect"), systemImage: "arrow.clockwise")
                        }
                        .help(L("Session.Reconnect"))
                        Button {
                            sessions.attach(tab)
                            dismiss()
                        } label: {
                            Label(L("Session.Attach"), systemImage: "rectangle.stack")
                        }
                        .help(L("Session.Attach"))
                    }
                }
                .onDisappear {
                    // Still detached when the window goes away = the user closed it.
                    if let t = sessions.tab(id: tab.id), t.isDetached { sessions.close(t) }
                }
        } else {
            Color.clear
                .frame(width: 1, height: 1)
                .onAppear { dismiss() }
        }
    }
}
