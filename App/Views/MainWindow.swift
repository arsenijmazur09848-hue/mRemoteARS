// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRCore

struct MainWindow: View {
    @Environment(DocumentStore.self) private var store
    @Environment(ConnectionTree.self) private var tree
    @Environment(Preferences.self) private var prefs
    @Environment(SessionManager.self) private var sessions
    @State private var started = false
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var tree = tree
        Group {
            if store.doc != nil {
                NavigationSplitView(columnVisibility: $columns) {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 220, ideal: 290, max: 520)
                } detail: {
                    DetailView()
                }
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { tree.addConnection() } label: {
                            Label(L("Menu.NewConnection"), systemImage: "plus")
                        }
                        .help(L("Menu.NewConnection"))
                        Button { tree.addFolder() } label: {
                            Label(L("Menu.NewFolder"), systemImage: "folder.badge.plus")
                        }
                        .help(L("Menu.NewFolder"))
                    }
                }
            } else {
                WelcomeView()
            }
        }
        .navigationTitle(store.fileName.isEmpty ? "mRemoteARS" : store.fileName)
        .background(WindowCloseGuard(store: store, sessions: sessions, isDirty: store.isDirty, fileURL: store.fileURL))
        .onChange(of: sessions.sessionFullScreen) { _, full in
            withAnimation { columns = full ? .detailOnly : .all }
        }
        .sheet(item: $tree.editing) { request in
            if let node = store.node(id: request.id) {
                ConnectionEditor(node: node, store: store)
                    .environment(store)
            }
        }
        .sheet(isPresented: Binding(get: { store.lockedURL != nil }, set: { _ in })) {
            UnlockSheet().environment(store)
        }
        .sheet(isPresented: $tree.showChangeMaster) {
            ChangeMasterPasswordSheet().environment(store)
        }
        .onAppear {
            guard !started else { return }
            started = true
            if prefs.reopenLastFile, let path = prefs.lastOpenedFile,
               FileManager.default.fileExists(atPath: path) {
                store.open(url: URL(fileURLWithPath: path))
            }
        }
    }
}

// MARK: - Empty state

struct WelcomeView: View {
    @Environment(DocumentStore.self) private var store

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 96, height: 96)
            Text("mRemoteARS").font(.largeTitle.weight(.semibold))
            Text(L("Welcome.Subtitle"))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 12) {
                Button(L("Menu.Open")) { store.openPanel() }
                    .keyboardShortcut(.defaultAction)
                Button(L("Menu.NewFile")) { store.newDocumentPanel() }
            }
            .controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Unsaved-changes guard for the window's close button

/// Puts a proxy in front of SwiftUI's window delegate: it asks about unsaved changes before
/// the window closes and forwards everything else to the original delegate. Also shows the
/// "edited" dot in the close button.
struct WindowCloseGuard: NSViewRepresentable {
    let store: DocumentStore
    let sessions: SessionManager
    let isDirty: Bool
    let fileURL: URL?

    func makeNSView(context: Context) -> GuardView {
        let v = GuardView()
        v.store = store
        v.sessions = sessions
        return v
    }

    func updateNSView(_ view: GuardView, context: Context) {
        view.store = store
        view.install()
        view.window?.isDocumentEdited = isDirty
        view.window?.representedURL = fileURL
    }

    final class GuardView: NSView {
        weak var store: DocumentStore?
        weak var sessions: SessionManager?
        private var proxy: CloseProxy?
        private var fullScreenObserver: NSObjectProtocol?

        deinit {
            if let o = fullScreenObserver { NotificationCenter.default.removeObserver(o) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }

        func install() {
            guard let window else { return }
            if sessions?.mainWindow !== window {
                sessions?.mainWindow = window
                if let o = fullScreenObserver { NotificationCenter.default.removeObserver(o) }
                fullScreenObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.sessions?.mainWindowExitedFullScreen() }
                    }
            }
            guard !(window.delegate is CloseProxy) else { return }
            let p = CloseProxy(original: window.delegate, store: store)
            proxy = p
            window.delegate = p
        }
    }

    final class CloseProxy: NSObject, NSWindowDelegate {
        weak var original: NSWindowDelegate?
        weak var store: DocumentStore?

        init(original: NSWindowDelegate?, store: DocumentStore?) {
            self.original = original
            self.store = store
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if let o = original, o.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))),
               o.windowShouldClose?(sender) == false { return false }
            return MainActor.assumeIsolated {
                guard let store else { return true }
                guard store.confirmDiscardIfDirty() else { return false }
                store.forgetChanges()
                return true
            }
        }

        override func responds(to aSelector: Selector!) -> Bool {
            super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            (original?.responds(to: aSelector) ?? false) ? original : nil
        }
    }
}
