// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import Foundation
import Observation
import MRCore

/// One open tab. A class with identity: the tab keeps its terminal (and the ssh process in
/// it) alive while it is not on screen, and a reconnect replaces the terminal, not the tab.
/// @Observable, so a title change redraws that one tab and nothing else.
@Observable
@MainActor
final class SessionTab: Identifiable {
    enum Kind: String, Codable {
        case ssh, sftp, rdp
    }

    let id = UUID()
    let kind: Kind
    let nodeID: String
    let panel: String

    /// Set when the user (or the remote shell) renamed the tab; otherwise the tab follows
    /// the connection's name.
    var customTitle: String?
    /// The connection's name when the tab was opened, for a node deleted meanwhile.
    var nameSnapshot: String
    /// The process ended (logout, network drop, failed login). The output stays on screen.
    var isEnded = false
    var exitCode: Int32?

    /// The terminal for ssh/sftp tabs. Not observed: it is an AppKit object the tab owns.
    @ObservationIgnored var terminal: TerminalSession?

    init(kind: Kind, node: MRNGNode, panel: String) {
        self.kind = kind
        self.nodeID = node.id
        self.panel = panel
        self.nameSnapshot = node.name
    }

    /// The title to show, given the connection's current name (nil if it was deleted).
    func title(nodeName: String?) -> String {
        if let customTitle { return customTitle }
        let base = nodeName ?? nameSnapshot
        return kind == .sftp ? base + " (SFTP)" : base
    }
}

/// One machine on the way to the target: what `ssh -J` needs to dial it, and the password
/// to answer with should it ask.
struct JumpHop {
    let user: String
    let host: String
    let port: Int
    let password: String

    /// `[user@]host[:port]`, IPv6 literals bracketed, `:22` left off.
    var spec: String {
        let literal = host.contains(":") ? "[\(host)]" : host
        let hostPort = port == 22 ? literal : "\(literal):\(port)"
        return user.isEmpty ? hostPort : "\(user)@\(hostPort)"
    }
}

/// Everything needed to start ssh/sftp for a tab, resolved from the document at connect
/// time (so a reconnect picks up edited credentials).
struct SSHLaunchInfo {
    let kind: SessionTab.Kind
    let host: String
    let port: Int
    let user: String
    let password: String
    let hops: [JumpHop]
}
