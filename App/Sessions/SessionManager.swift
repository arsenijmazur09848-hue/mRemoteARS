// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import AppKit
import Observation
import MRCore

/// Open tabs, grouped into panels (mRemoteNG's top-level tabs), and remembering them
/// between launches.
@Observable
@MainActor
final class SessionManager {
    let store: DocumentStore

    private(set) var tabs: [SessionTab] = []
    var selectedTabID: UUID? {
        didSet {
            if let tab = selectedTab { lastSelectedByPanel[tab.panel] = tab.id }
            schedulePersist()
        }
    }
    private(set) var selectedPanel: String?
    /// The main window is in full screen showing only the session (no sidebar, no tab bar).
    private(set) var sessionFullScreen = false

    /// The main window, for full screen. Set by the window itself.
    @ObservationIgnored weak var mainWindow: NSWindow?

    @ObservationIgnored private var lastSelectedByPanel: [String: UUID] = [:]
    @ObservationIgnored private var persistTask: Task<Void, Never>?
    @ObservationIgnored private let prefs = Preferences.shared

    init(store: DocumentStore) {
        self.store = store
        store.addDocumentObserver { [weak self] event in
            guard let self else { return }
            switch event {
            case .changed:
                self.closeAll(persist: false)
                if self.store.lockedURL == nil { self.restore() }
            case .unlocked:
                if self.tabs.isEmpty { self.restore() }
            }
        }
    }

    // MARK: - Queries

    /// The tab on screen in the main window (detached tabs are in their own windows).
    var selectedTab: SessionTab? { tabs.first { $0.id == selectedTabID && !$0.isDetached } }

    /// Tabs shown in the main window's tab bars.
    var dockedTabs: [SessionTab] { tabs.filter { !$0.isDetached } }

    func tab(id: UUID) -> SessionTab? { tabs.first { $0.id == id } }

    /// Panels in the order their first tab was opened.
    var panels: [String] {
        var seen = Set<String>()
        return dockedTabs.compactMap { seen.insert($0.panel).inserted ? $0.panel : nil }
    }

    func tabs(in panel: String?) -> [SessionTab] { dockedTabs.filter { $0.panel == panel } }

    /// Ids of connections with a live tab, for the sidebar's badge.
    var connectedNodeIDs: Set<String> {
        Set(tabs.lazy.filter { !$0.isEnded }.map(\.nodeID))
    }

    func title(of tab: SessionTab) -> String {
        tab.title(nodeName: node(for: tab)?.name)
    }

    /// The connection behind a tab: its own copy for a temporary tab, else the document's
    /// (nil when it was deleted meanwhile).
    func node(for tab: SessionTab) -> MRNGNode? {
        tab.temporaryNode ?? store.node(id: tab.nodeID)
    }

    // MARK: - Opening

    /// Open the connection the way its protocol says.
    func connect(_ node: MRNGNode) {
        guard !node.isContainer else { return }
        switch node.kind {
        case .ssh:
            open(.ssh, node)
        case .rdp:
            open(.rdp, node)
        case .externalApp:
            if let tool = prefs.externalTool(named: node.externalApp) {
                run(tool, on: node, titled: node.name)
            } else {
                Alerts.info(L("Tools.MissingTitle"),
                            node.externalApp.isEmpty ? L("Tools.NoneSet") : L("Tools.Missing", node.externalApp))
            }
        case .unsupported:
            Alerts.info(L("Session.UnsupportedTitle"), L("Session.UnsupportedBody", node.protocolType))
        }
    }

    func openSFTP(_ node: MRNGNode) {
        guard node.kind == .ssh else { return }
        open(.sftp, node)
    }

    private func open(_ kind: SessionTab.Kind, _ node: MRNGNode, select: Bool = true, wake: Bool = true) {
        // A dead tab of the same connection comes back to life in place instead of a
        // second tab appearing next to it. A live one is left alone: opening again while
        // connected means another session.
        if let dead = tabs.first(where: { $0.nodeID == node.id && $0.kind == kind && $0.isEnded }) {
            reconnect(dead)
            return
        }
        let panel = node.panel.isEmpty ? "General" : node.panel
        let tab = SessionTab(kind: kind, node: node, panel: panel)
        start(tab, node: node, wake: wake)
        tabs.append(tab)
        if select {
            selectedPanel = panel
            selectedTabID = tab.id
        }
        schedulePersist()
    }

    /// Start a tab's session — first waking the machine when the connection asks for it.
    private func start(_ tab: SessionTab, node: MRNGNode, wake: Bool = true) {
        if wake, tab.kind != .tool, node.wakeOnConnect, let mac = node.wakeMACBytes {
            beginWake(tab, node: node, mac: mac)
        } else {
            launch(tab, node: node)
        }
    }

    private func launch(_ tab: SessionTab, node: MRNGNode) {
        tab.wake = nil
        tab.isEnded = false
        tab.exitCode = nil
        let token = UUID()
        tab.runToken = token
        switch tab.kind {
        case .ssh, .sftp:
            let info = SSHLaunchInfo(kind: tab.kind, host: node.hostname, port: node.port,
                                     user: node.username, password: store.password(for: node),
                                     hops: hops(for: node))
            tab.terminal = TerminalSession(launch: info,
                                           onTitle: { [weak self, weak tab] title in
                                               guard let self, let tab, tab.runToken == token,
                                                     self.prefs.titleFromTerminal,
                                                     !title.isEmpty else { return }
                                               tab.customTitle = title
                                           },
                                           onExit: { [weak self, weak tab] code in
                                               guard let self, let tab, tab.runToken == token else { return }
                                               self.ended(tab, code: code)
                                           })
        case .tool:
            guard let tool = tab.tool else { return }
            let command = ToolMacros.expand(tool.commandLine, node: node)
            tab.terminal = TerminalSession(toolCommand: command,
                                           password: tool.usesPassword ? store.password(for: node) : "",
                                           onTitle: { _ in },
                                           onExit: { [weak self, weak tab] code in
                                               guard let self, let tab, tab.runToken == token else { return }
                                               self.ended(tab, code: code)
                                           })
        case .rdp:
            var password = tab.isTemporary ? tab.temporaryPassword : store.password(for: node)
            NSLog("[mRemoteARS] RDP %@: user %ld chars, domain %ld chars, stored password %@, decrypted %ld chars",
                  node.hostname, node.username.count, node.domain.count,
                  node.encryptedPassword.isEmpty ? "none" : "present", password.count)
            if password.isEmpty {
                guard let typed = askPassword(for: node, allowSave: !tab.isTemporary) else {
                    tab.isEnded = true
                    return
                }
                password = typed
            }
            let gatewayPassword = tab.isTemporary ? "" : store.decrypt(node.gatewayEncryptedPassword)
            let info = RDPLaunchInfo(node: node, password: password, gatewayPassword: gatewayPassword)
            tab.rdp = RDPSession(launch: info,
                                 onEnded: { [weak self, weak tab] in
                                     guard let self, let tab, tab.runToken == token else { return }
                                     self.ended(tab, code: nil)
                                 },
                                 onNeedsReconnect: { [weak self, weak tab] in
                                     // Learned that the server needs the legacy graphics
                                     // path: start over on it.
                                     guard let self, let tab, tab.runToken == token else { return }
                                     DispatchQueue.main.async { self.reconnect(tab, wake: false) }
                                 })
        }
    }

    /// Asks for a password the connection doesn't have. With "save" ticked it is encrypted
    /// into the document (saved with the file); otherwise it is used for this session only.
    private func askPassword(for node: MRNGNode, allowSave: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = L("Password.AskTitle", node.name)
        let user = node.domain.isEmpty ? node.username : node.domain + "\\" + node.username
        alert.informativeText = user.isEmpty ? node.hostname : "\(user) @ \(node.hostname)"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        let save = NSButton(checkboxWithTitle: L("Password.Save"), target: nil, action: nil)
        save.state = .off
        let stack = NSStackView(views: allowSave ? [field, save] : [field])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: allowSave ? 52 : 24)
        alert.accessoryView = stack
        alert.addButton(withTitle: L("Detail.Connect"))
        alert.addButton(withTitle: L("Common.Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return nil }
        if allowSave, save.state == .on { store.setPassword(field.stringValue, for: node) }
        return field.stringValue
    }

    /// Run an External Tool against a connection, in a terminal tab.
    func run(_ tool: ExternalTool, on node: MRNGNode, titled title: String? = nil) {
        let tab = SessionTab(kind: .tool, node: node, panel: node.panel.isEmpty ? "General" : node.panel, tool: tool)
        tab.customTitle = title ?? "\(tool.name): \(node.name)"
        start(tab, node: node)
        tabs.append(tab)
        select(tab)
    }

    /// A connection that is not in the document (an .rdp file or rdp:// link).
    func openTemporary(_ node: MRNGNode, password: String) {
        let tab = SessionTab(kind: .rdp, node: node, panel: node.panel.isEmpty ? "General" : node.panel,
                             temporaryPassword: password)
        start(tab, node: node)
        tabs.append(tab)
        select(tab)
    }

    func sendCtrlAltDel(_ tab: SessionTab) {
        tab.rdp?.sendCtrlAltDel()
    }

    /// The jump hosts in front of `node`, outermost first, with their own passwords.
    private func hops(for node: MRNGNode) -> [JumpHop] {
        node.jumpChain(resolve: { self.store.node(id: $0) }).map {
            JumpHop(user: $0.username, host: $0.hostname, port: $0.port, password: store.password(for: $0))
        }
    }

    private func ended(_ tab: SessionTab, code: Int32?) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        tab.isEnded = true
        tab.exitCode = code
        if prefs.closeTabOnExit { close(tab) }
    }

    // MARK: - Wake-on-LAN

    /// How long to wait for a woken machine's port to open.
    private let wakeTimeout: TimeInterval = 180

    /// Wake the machine behind a connection without opening anything.
    func wake(_ node: MRNGNode) {
        guard let mac = node.wakeMACBytes else {
            Alerts.info(L("Wake.NoMACTitle"), L("Wake.NoMACBody", node.name))
            return
        }
        do {
            try WakeOnLAN.send(mac: mac, to: node.wakeBroadcast)
        } catch {
            Alerts.info(L("Wake.FailedTitle"), Self.describe(error))
        }
    }

    /// Show the waking screen in the tab, wake the machine if it is not up, wait until its
    /// RDP/SSH port answers, then connect.
    private func beginWake(_ tab: SessionTab, node: MRNGNode, mac: [UInt8]) {
        tab.terminate()
        tab.isEnded = false
        tab.exitCode = nil
        let token = UUID()
        tab.runToken = token
        let host = node.hostname, port = node.port, target = node.wakeBroadcast, timeout = wakeTimeout
        tab.wake = SessionTab.WakeState(phase: .checking, port: port)

        tab.wakeTask = Task { [weak self, weak tab] in
            // Already on: connect straight away.
            var up = await WakeOnLAN.isListening(host: host, port: port, timeout: 1.5)
            if !up {
                guard let tab, tab.runToken == token, !Task.isCancelled else { return }
                do {
                    try WakeOnLAN.send(mac: mac, to: target)
                } catch {
                    tab.wake?.phase = .failed(Self.describe(error))
                    return
                }
                tab.wake?.phase = .waking
                let deadline = Date().addingTimeInterval(timeout)
                var lastSent = Date()
                while !up, Date() < deadline {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled || tab.runToken != token { return }
                    up = await WakeOnLAN.isListening(host: host, port: port, timeout: 2)
                    // A packet can be missed while the card is still settling: send again now and then.
                    if !up, Date().timeIntervalSince(lastSent) > 20 {
                        try? WakeOnLAN.send(mac: mac, to: target)
                        lastSent = Date()
                    }
                }
                if !up {
                    tab.wake?.phase = .failed(L("Wake.Timeout", Int(timeout / 60), host, port))
                    return
                }
                // The port opens a moment before the service is fully ready to log in.
                try? await Task.sleep(for: .seconds(3))
            }
            guard let self, let tab, tab.runToken == token, !Task.isCancelled else { return }
            self.launch(tab, node: self.node(for: tab) ?? node)
        }
    }

    /// Stop waiting and connect now.
    func connectNow(_ tab: SessionTab) {
        guard let node = node(for: tab) else { return }
        tab.terminate()
        launch(tab, node: node)
    }

    /// Stop waiting; the tab shows as ended.
    func cancelWake(_ tab: SessionTab) {
        tab.terminate()
        tab.isEnded = true
    }

    private static func describe(_ error: Error) -> String {
        switch error as? WakeOnLAN.Failure {
        case .badMAC?: return L("Wake.BadMAC")
        case .cannotResolve(let host)?: return L("Wake.CannotResolve", host)
        case .socket(let code)?: return String(cString: strerror(code))
        case nil: return error.localizedDescription
        }
    }

    // MARK: - Tab actions

    func reconnect(_ tab: SessionTab, wake: Bool = true) {
        guard let node = node(for: tab) else {
            Alerts.info(L("Session.NodeGoneTitle"), L("Session.NodeGoneBody", tab.nameSnapshot))
            return
        }
        tab.terminate()
        start(tab, node: node, wake: wake)
        selectedPanel = tab.panel
        selectedTabID = tab.id
    }

    func duplicate(_ tab: SessionTab) {
        guard let node = node(for: tab) else { return }
        let copy = SessionTab(kind: tab.kind, node: node, panel: tab.panel,
                              temporaryPassword: tab.isTemporary ? tab.temporaryPassword : nil, tool: tab.tool)
        copy.customTitle = tab.kind == .tool ? tab.customTitle : nil
        start(copy, node: node)
        if let i = tabs.firstIndex(where: { $0 === tab }) { tabs.insert(copy, at: i + 1) } else { tabs.append(copy) }
        selectedTabID = copy.id
        schedulePersist()
    }

    func close(_ tab: SessionTab) {
        tab.terminate()
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: index)
        if selectedTabID == tab.id {
            // The neighbour in the same panel, else any tab.
            let samePanel = tabs(in: tab.panel)
            let before = samePanel.last { other in (tabs.firstIndex { $0 === other } ?? 0) < index }
            let next = before ?? samePanel.first ?? tabs.last
            selectedPanel = next?.panel
            selectedTabID = next?.id
        }
        schedulePersist()
    }

    func closeSelected() {
        if let tab = selectedTab { close(tab) }
    }

    // MARK: - Separate windows and full screen

    /// Take a tab out of the main window; the caller opens its window. The session keeps
    /// running: only its view moves.
    func detach(_ tab: SessionTab) {
        guard tabs.contains(where: { $0 === tab }), !tab.isDetached else { return }
        let wasSelected = selectedTabID == tab.id
        tab.isDetached = true
        if wasSelected {
            let next = tabs(in: tab.panel).first ?? dockedTabs.first
            selectedPanel = next?.panel
            selectedTabID = next?.id
        }
        if dockedTabs.isEmpty, sessionFullScreen { toggleFullScreen() }
    }

    /// Back into the main window's tab bar, selected.
    func attach(_ tab: SessionTab) {
        guard tab.isDetached else { return }
        tab.isDetached = false
        select(tab)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    /// Full screen for whatever window is in front: the main window shows just the session
    /// (sidebar and tab bars hidden, ⌘⇧[ ⌘⇧] still switch tabs); a session window simply
    /// goes full screen.
    func toggleFullScreen() {
        guard let main = mainWindow else { NSApp.keyWindow?.toggleFullScreen(nil); return }
        if let key = NSApp.keyWindow, key !== main {
            key.toggleFullScreen(nil)
            return
        }
        if main.styleMask.contains(.fullScreen) {
            main.toggleFullScreen(nil)          // the exit notification resets the rest
        } else {
            guard selectedTab != nil else { main.toggleFullScreen(nil); return }
            sessionFullScreen = true
            main.toolbar?.isVisible = false
            main.toggleFullScreen(nil)
        }
    }

    /// The main window left full screen, by any means (menu, green button, Esc).
    func mainWindowExitedFullScreen() {
        guard sessionFullScreen else { return }
        sessionFullScreen = false
        mainWindow?.toolbar?.isVisible = true
    }

    func closeAll(persist: Bool = true) {
        for tab in tabs { tab.terminate() }
        tabs.removeAll()
        selectedTabID = nil
        selectedPanel = nil
        lastSelectedByPanel = [:]
        if persist { schedulePersist() }
    }

    func rename(_ tab: SessionTab) {
        let alert = NSAlert()
        alert.messageText = L("Session.RenameTitle")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = title(of: tab)
        alert.accessoryView = field
        alert.addButton(withTitle: L("Common.Save"))
        alert.addButton(withTitle: L("Common.Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let value = field.stringValue.trimmingCharacters(in: .whitespaces)
        tab.customTitle = value.isEmpty ? nil : value
    }

    func copyPassword(_ tab: SessionTab) {
        if tab.isTemporary { Clipboard.copy(tab.temporaryPassword); return }
        guard let node = store.node(id: tab.nodeID) else { return }
        Clipboard.copy(store.password(for: node))
    }

    /// Drag-and-drop reorder within a panel: `dragged` goes right before `target`.
    func move(_ draggedID: UUID, before target: SessionTab) {
        guard let from = tabs.firstIndex(where: { $0.id == draggedID }), tabs[from] !== target,
              tabs[from].panel == target.panel else { return }
        let moved = tabs.remove(at: from)
        let to = tabs.firstIndex(where: { $0 === target }) ?? tabs.count
        tabs.insert(moved, at: to)
        schedulePersist()
    }

    // MARK: - Selection

    func select(_ tab: SessionTab) {
        selectedPanel = tab.panel
        selectedTabID = tab.id
    }

    func selectPanel(_ panel: String) {
        selectedPanel = panel
        let inPanel = tabs(in: panel)
        if let remembered = lastSelectedByPanel[panel], inPanel.contains(where: { $0.id == remembered }) {
            selectedTabID = remembered
        } else {
            selectedTabID = inPanel.first?.id
        }
    }

    /// Next / previous tab across all panels, in the order the bars show them.
    func selectAdjacent(_ delta: Int) {
        // Over the main window's tabs only.
        let ordered = panels.flatMap { tabs(in: $0) }
        guard !ordered.isEmpty else { return }
        let current = ordered.firstIndex { $0.id == selectedTabID } ?? (delta > 0 ? -1 : 0)
        let next = ordered[((current + delta) % ordered.count + ordered.count) % ordered.count]
        select(next)
    }

    // MARK: - Remember open tabs per file

    private struct Saved: Codable {
        struct Item: Codable { let nodeID: String; let kind: SessionTab.Kind }
        let items: [Item]
        let selected: Int?
    }

    private var savedKey: String? { store.fileURL.map { "openSessions:" + $0.path } }

    /// Writes are debounced: closing ten tabs is one write, not ten.
    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    private func persist() {
        guard let key = savedKey else { return }
        guard prefs.restoreSessions else { UserDefaults.standard.removeObject(forKey: key); return }
        let kept = tabs.filter { !$0.isTemporary && $0.kind != .tool }
        let items = kept.map { Saved.Item(nodeID: $0.nodeID, kind: $0.kind) }
        let state = Saved(items: items, selected: kept.firstIndex { $0.id == selectedTabID })
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func restore() {
        guard prefs.restoreSessions, let key = savedKey,
              let data = UserDefaults.standard.data(forKey: key),
              let state = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        for item in state.items {
            guard let node = store.node(id: item.nodeID), node.kind != .unsupported,
                  item.kind == .rdp ? node.kind == .rdp : node.kind == .ssh else { continue }
            open(item.kind, node, select: false, wake: false)
        }
        if let i = state.selected, tabs.indices.contains(i) { select(tabs[i]) } else if let first = tabs.first { select(first) }
    }
}
