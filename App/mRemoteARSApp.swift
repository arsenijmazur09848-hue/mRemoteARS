// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI
import AppKit

@main
struct MRemoteARSApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: DocumentStore
    @State private var tree: ConnectionTree
    @State private var sessions: SessionManager

    init() {
        let store = DocumentStore()
        _store = State(initialValue: store)
        // The tree registers for document events before the sessions, so a newly opened
        // file has its sidebar ready before its tabs are restored.
        _tree = State(initialValue: ConnectionTree(store: store))
        let sessions = SessionManager(store: store)
        _sessions = State(initialValue: sessions)
        AppDelegate.store = store
        RDPLinks.sessions = sessions
        // OpenSSL's legacy provider (MD4) for NTLM against non-domain Windows hosts.
        RDPClient.initCrypto()
        KeyboardLayoutID.startWatching()
    }

    var body: some Scene {
        // One window, one file: two windows on one file would be two copies of the tree
        // and the last save would win.
        Window("mRemoteARS", id: "main") {
            MainWindow()
                .onOpenURL { RDPLinks.open([$0]) }
                .environment(store)
                .environment(tree)
                .environment(sessions)
                .environment(Preferences.shared)
        }
        .defaultSize(width: 1100, height: 720)
        .commands { AppCommands(store: store, tree: tree, sessions: sessions) }

        // A tab taken out of the main window.
        WindowGroup(id: "session", for: UUID.self) { $tabID in
            SessionWindow(tabID: tabID)
                .environment(store)
                .environment(tree)
                .environment(sessions)
                .environment(Preferences.shared)
        }
        .defaultSize(width: 1100, height: 720)

        Settings {
            SettingsView()
                .environment(Preferences.shared)
        }
    }
}

/// Asks about unsaved changes before quitting.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static weak var store: DocumentStore?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let ok = AppDelegate.store?.confirmDiscardIfDirty() ?? true
            if ok { RemoteClipboard.isTerminating = true }
            return ok ? .terminateNow : .terminateCancel
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { RemoteClipboard.cleanCache() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// .rdp files from the Finder and rdp:// links.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { RDPLinks.open(urls) }
    }
}

// MARK: - Menu

struct AppCommands: Commands {
    let store: DocumentStore
    let tree: ConnectionTree
    let sessions: SessionManager
    @Environment(\.openWindow) private var openWindow
    private var prefs: Preferences { Preferences.shared }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L("Menu.NewFile")) { store.newDocumentPanel() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(L("Menu.Open")) { store.openPanel() }
                .keyboardShortcut("o")
            Divider()
            Button(L("Menu.CloseFile")) { store.close() }
                .disabled(store.fileURL == nil)
        }
        CommandGroup(replacing: .saveItem) {
            // ⌘W closes the tab on screen; with no tab, the window.
            Button(sessions.selectedTab != nil ? L("Menu.CloseTab") : L("Menu.CloseWindow")) {
                // Only the main window's ⌘W closes a tab; in a session window or Settings it
                // closes that window (a session window's close ends its own session).
                if sessions.selectedTab != nil, NSApp.keyWindow == nil || NSApp.keyWindow === sessions.mainWindow {
                    sessions.closeSelected()
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w")
            Button(L("Menu.Save")) { store.save() }
                .keyboardShortcut("s")
                .disabled(store.doc == nil || store.lockedURL != nil)
        }
        CommandGroup(after: .importExport) {
            Button(L("Menu.ImportRDP")) { store.importRDPFilesPanel(into: store.container(for: tree.selectedNode)) }
                .disabled(store.doc == nil)
            Button(L("Menu.ImportRoyal")) { store.importRoyalTSPanel() }
                .disabled(store.doc == nil)
        }
        CommandMenu(L("Menu.Session")) {
            Button(L("Menu.Connect")) { if let node = tree.selectedNode { sessions.connect(node) } }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(tree.selectedNode?.isContainer ?? true)
            Button(L("Session.OpenSFTP")) { if let node = tree.selectedNode { sessions.openSFTP(node) } }
                .disabled(tree.selectedNode?.kind != .ssh)
            Divider()
            Button(L("Session.Detach")) {
                if let tab = sessions.selectedTab {
                    sessions.detach(tab)
                    openWindow(id: "session", value: tab.id)
                }
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(sessions.selectedTab == nil)
            Button(L("Menu.FullScreen")) { sessions.toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
            Button(L("Session.Reconnect")) { if let tab = sessions.selectedTab { sessions.reconnect(tab) } }
                .keyboardShortcut("r")
                .disabled(sessions.selectedTab == nil)
            Button(L("Session.Duplicate")) { if let tab = sessions.selectedTab { sessions.duplicate(tab) } }
                .disabled(sessions.selectedTab == nil)
            Button(L("Session.Rename")) { if let tab = sessions.selectedTab { sessions.rename(tab) } }
                .disabled(sessions.selectedTab == nil)
            Button(L("Session.CtrlAltDel")) { if let tab = sessions.selectedTab { sessions.sendCtrlAltDel(tab) } }
                .disabled(sessions.selectedTab?.kind != .rdp)
            Divider()
            Button(L("Menu.NextTab")) { sessions.selectAdjacent(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(sessions.tabs.count < 2)
            Button(L("Menu.PreviousTab")) { sessions.selectAdjacent(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(sessions.tabs.count < 2)
            Divider()
            Button(L("Menu.ZoomIn")) { prefs.zoomTerminal(1) }
                .keyboardShortcut("=")
            Button(L("Menu.ZoomOut")) { prefs.zoomTerminal(-1) }
                .keyboardShortcut("-")
            Button(L("Menu.ZoomReset")) { prefs.terminalFontSize = 13 }
                .keyboardShortcut("0")
            Divider()
            Button(L("Menu.CloseAllTabs")) { sessions.closeAll() }
                .disabled(sessions.tabs.isEmpty)
        }
        CommandMenu(L("Menu.Connections")) {
            Button(L("Menu.NewConnection")) { tree.addConnection() }
                .keyboardShortcut("n")
                .disabled(store.doc == nil)
            Button(L("Menu.NewFolder")) { tree.addFolder() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(store.doc == nil)
            Divider()
            Button(L("Menu.Edit")) { tree.editSelected() }
                .keyboardShortcut("e")
                .disabled(tree.selection == nil)
            Button(L("Menu.Duplicate")) { tree.duplicateSelected() }
                .keyboardShortcut("d")
                .disabled(tree.selection == nil)
            Button(L("Menu.MoveToTop")) { tree.moveSelectedToTopLevel() }
                .disabled(tree.selectedNode?.parent == nil)
            Divider()
            Button(L("Menu.ExpandAll")) { tree.expandAll() }
                .disabled(store.doc == nil)
            Button(L("Menu.CollapseAll")) { tree.collapseAll() }
                .disabled(store.doc == nil)
            Divider()
            Button(L("Menu.ChangeMaster")) { tree.showChangeMaster = true }
                .disabled(store.doc == nil || store.lockedURL != nil)
        }
    }
}
