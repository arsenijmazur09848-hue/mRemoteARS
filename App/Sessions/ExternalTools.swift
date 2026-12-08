// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — based on mRemoteNXT, Copyright (c) 2026 Razvan Cremenescu
// Modifications Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import Foundation
import MRCore

/// A command line run against a connection in a terminal tab, with mRemoteNG's macros:
/// %Host% %Hostname% %Port% %Username% %User% %Domain% %Name% %Description% %Password%.
struct ExternalTool: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var commandLine: String

    static let defaults: [ExternalTool] = [
        ExternalTool(name: "Ping", commandLine: "ping -c 5 %Host%"),
        ExternalTool(name: "Traceroute", commandLine: "traceroute %Host%"),
        ExternalTool(name: "Open in Browser", commandLine: "open http://%Host%"),
    ]

    var usesPassword: Bool { commandLine.contains("%Password%") }
}

enum ToolMacros {
    /// The password never becomes part of the command line (visible to every process of
    /// this user in `ps`): %Password% expands to a reference to this environment variable.
    static let passwordVariable = "ARS_PASSWORD"

    /// One literal shell word. Without quoting, a connection named `x; rm -rf ~` would run as
    /// two commands — and confCons files get passed around between people.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Macros are substituted already quoted: write `ping %Host%`, not `ping "%Host%"`.
    static func expand(_ template: String, node: MRNGNode) -> String {
        var s = template
        let values: [String: String] = [
            "%Host%": node.hostname, "%Hostname%": node.hostname,
            "%Username%": node.username, "%User%": node.username,
            "%Port%": "\(node.port)", "%Domain%": node.domain,
            "%Name%": node.name, "%Description%": node.descr,
        ]
        for (macro, value) in values {
            s = s.replacingOccurrences(of: macro, with: shellQuoted(value), options: .caseInsensitive)
        }
        return s.replacingOccurrences(of: "%Password%", with: "\"$\(passwordVariable)\"", options: .caseInsensitive)
    }
}
