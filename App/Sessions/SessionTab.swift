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
        /// An External Tool's command line running in a terminal.
        case tool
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
    /// Shown in a window of its own instead of the main window's tab bar.
    var isDetached = false
    /// Waking the machine with Wake-on-LAN before connecting; nil otherwise.
    var wake: WakeState?
    /// Runs the wake-and-wait. Cancelled with the tab.
    @ObservationIgnored var wakeTask: Task<Void, Never>?

    /// The terminal for ssh/sftp tabs. Not observed: it is an AppKit object the tab owns.
    @ObservationIgnored var terminal: TerminalSession?
    /// The desktop of an RDP tab.
    @ObservationIgnored var rdp: RDPSession?
    /// Changes on every (re)connect. Callbacks from a terminal or desktop that was replaced
    /// carry the old value and are ignored — a hung-up ssh must not mark the new one ended.
    @ObservationIgnored var runToken = UUID()

    /// Opened from an .rdp file or an rdp:// link: the connection is not in the document, so
    /// the tab keeps it (and the password typed for it) itself and is never remembered.
    let temporaryNode: MRNGNode?
    let temporaryPassword: String

    var isTemporary: Bool { temporaryNode != nil }

    /// For a .tool tab: the tool it runs (its command line is expanded at each start, so a
    /// reconnect picks up edited host or credentials).
    let tool: ExternalTool?

    init(kind: Kind, node: MRNGNode, panel: String, temporaryPassword: String? = nil, tool: ExternalTool? = nil) {
        self.kind = kind
        self.nodeID = node.id
        self.panel = panel
        self.nameSnapshot = node.name
        self.temporaryNode = temporaryPassword == nil ? nil : node
        self.temporaryPassword = temporaryPassword ?? ""
        self.tool = tool
    }

    /// Stop whatever runs in the tab.
    func terminate() {
        wakeTask?.cancel()
        wakeTask = nil
        wake = nil
        terminal?.terminate()
        terminal = nil
        rdp?.terminate()
        rdp = nil
    }

    struct WakeState: Equatable {
        enum Phase: Equatable {
            /// Seeing whether it is already up.
            case checking
            /// Magic packet sent; waiting for the port to open.
            case waking
            case failed(String)
        }
        var phase: Phase
        let started = Date()
        let port: Int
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

/// Everything needed to open an RDP desktop, resolved from the document at connect time.
struct RDPLaunchInfo {
    struct Gateway {
        let host: String
        let detect: Bool
        let sameCredentials: Bool
        let user: String
        let domain: String
        let password: String
    }

    let name: String
    let host: String
    let port: Int
    let user: String
    let domain: String
    let password: String
    /// mRemoteNG's Resolution: FitToWindow, SmartSize, Fullscreen or Res<W>x<H>.
    let resolution: String
    let automaticResize: Bool
    /// Folder shared with the session as a drive; nil = nothing on this Mac is reachable.
    let sharedFolder: String?
    let gateway: Gateway?

    @MainActor
    init(node: MRNGNode, password: String, gatewayPassword: String) {
        name = node.name
        host = node.hostname
        port = node.port
        user = node.username
        domain = node.domain
        self.password = password
        resolution = node.resolution
        automaticResize = node.automaticResize
        // The connection decides WHETHER a folder is shared (RedirectDiskDrives, inheritable);
        // its own path wins, else the folder chosen in Settings.
        if node.redirectDiskDrives {
            let own = node.redirectDiskDrivesCustom
            let fallback = Preferences.shared.rdpSharedFolder
            let path = own.isEmpty ? fallback : own
            sharedFolder = path.isEmpty ? nil : path
        } else {
            sharedFolder = nil
        }
        let usage = node.gatewayUsageMethod
        if (usage == "Always" || usage == "Detect"), !node.gatewayHostname.isEmpty {
            gateway = Gateway(host: node.gatewayHostname, detect: usage == "Detect",
                              sameCredentials: node.gatewayUseConnectionCredentials != "No",
                              user: node.gatewayUsername, domain: node.gatewayDomain,
                              password: gatewayPassword)
        } else {
            gateway = nil
        }
    }
}
