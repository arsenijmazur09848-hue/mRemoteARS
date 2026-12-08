// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import Foundation

/// The protocols mRemoteARS can open. Everything else in a file (Telnet, VNC, HTTP…) is kept
/// as it is and written back on save, but shown as unsupported.
public enum ConnectionKind: String, CaseIterable, Sendable {
    case ssh
    case rdp
    /// mRemoteNG's "IntApp": runs the External Tool named in ExtApp against the connection.
    case externalApp
    case unsupported

    public init(protocolType: String) {
        switch protocolType {
        case "SSH1", "SSH2": self = .ssh
        case "RDP": self = .rdp
        case "IntApp": self = .externalApp
        default: self = .unsupported
        }
    }
}

public extension MRNGNode {
    var kind: ConnectionKind { isContainer ? .unsupported : ConnectionKind(protocolType: protocolType) }

    /// Path of folder names from the top of the tree down to this node's parent.
    var folderPath: [String] {
        var out: [String] = []
        var p = parent
        while let cur = p { out.insert(cur.name, at: 0); p = cur.parent }
        return out
    }
}

public extension ConfCons {
    /// An empty mRemoteNG 2.6 document under the default passphrase — what "New" creates.
    static func makeEmpty(iterations: Int = 1000) -> ConfCons? {
        guard let protectedBlob = MRNGCrypto.makeProtected(password: MRNGCrypto.defaultPassword,
                                                           iterations: iterations) else { return nil }
        return ConfCons(encryptionEngine: "AES", blockCipherMode: "GCM", kdfIterations: iterations,
                        fullFileEncryption: false, protected: protectedBlob, confVersion: "2.6",
                        roots: [])
    }

    /// Id → node for the whole tree. Build once after a structural change instead of
    /// walking the tree on every lookup.
    func makeIndex() -> [String: MRNGNode] {
        var out: [String: MRNGNode] = [:]
        out.reserveCapacity(256)
        func walk(_ n: MRNGNode) { out[n.id] = n; n.children.forEach(walk) }
        roots.forEach(walk)
        return out
    }
}
