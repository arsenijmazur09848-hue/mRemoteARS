// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — based on mRemoteNXT, Copyright (c) 2026 Razvan Cremenescu
// Modifications Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import AppKit
import MRCore

/// .rdp files opened from the Finder and rdp:// links connect straight away, without being
/// saved into the document (File › Import .rdp Files does that).
@MainActor
enum RDPLinks {
    weak static var sessions: SessionManager?
    /// The same URL can arrive twice (the app delegate and SwiftUI both hear about it).
    private static var recent: [(key: String, at: Date)] = []

    static func canHandle(_ url: URL) -> Bool {
        url.isFileURL ? url.pathExtension.lowercased() == "rdp" : url.scheme?.lowercased() == "rdp"
    }

    static func open(_ urls: [URL]) {
        let now = Date()
        recent.removeAll { now.timeIntervalSince($0.at) > 3 }
        for url in urls where canHandle(url) {
            let key = url.absoluteString
            guard !recent.contains(where: { $0.key == key }) else { continue }
            recent.append((key, now))
            // Let the window come up first when the app was launched by the file.
            DispatchQueue.main.async { handle(url) }
        }
    }

    private static func handle(_ url: URL) {
        guard let sessions else { return }
        let settings: RDPFile.Settings
        let name: String
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url) else {
                Alerts.error(L("RDPOpen.FailedTitle"), L("RDPOpen.Unreadable", url.lastPathComponent))
                return
            }
            settings = RDPFile.parse(data: data)
            name = url.deletingPathExtension().lastPathComponent
        } else {
            settings = RDPFile.parse(uri: url.absoluteString) ?? [:]
            name = ""
        }
        guard let node = RDPFile.makeConnection(name: name, settings: settings) else {
            Alerts.error(L("RDPOpen.FailedTitle"), L("RDPOpen.NoAddress", url.isFileURL ? url.lastPathComponent : url.absoluteString))
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        guard let password = askCredentials(for: node) else { return }
        sessions.openTemporary(node, password: password)
    }

    /// User (prefilled from the file) and password. The password is not saved anywhere.
    private static func askCredentials(for node: MRNGNode) -> String? {
        let alert = NSAlert()
        let port = node.port == 3389 ? "" : ":\(node.port)"
        alert.messageText = L("RDPOpen.Title", node.hostname + port)
        alert.informativeText = L("RDPOpen.NotSaved")
        let user = NSTextField(string: node.domain.isEmpty ? node.username : node.domain + "\\" + node.username)
        user.placeholderString = L("Editor.Username")
        let pass = NSSecureTextField(string: "")
        pass.placeholderString = L("Editor.Password")
        let stack = NSStackView(views: [user, pass])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 280, height: 52)
        for f in [user, pass] { f.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        alert.accessoryView = stack
        alert.addButton(withTitle: L("Detail.Connect"))
        alert.addButton(withTitle: L("Common.Cancel"))
        alert.window.initialFirstResponder = user.stringValue.isEmpty ? user : pass
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        var name = user.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var domain = ""
        if let r = name.range(of: "\\") {
            domain = String(name[..<r.lowerBound])
            name = String(name[r.upperBound...])
        }
        node.attributes["Username"] = name
        node.attributes["Domain"] = domain
        return pass.stringValue
    }
}
