// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import AppKit
import Security

// MARK: - Localization

/// Localized string from Localizable.strings (en / ru). The language follows the system
/// unless overridden in Settings (takes effect after a restart).
func L(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

/// Localized format string with arguments: L("Import.Done", 3, 5).
func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: NSLocalizedString(key, comment: ""), arguments: args)
}

// MARK: - Icons

/// mRemoteNG's connection icons. Names match the `Icon` attribute in confCons.xml.
@MainActor
enum IconLibrary {
    static let names: [String] = [
        "Anti Virus", "Backup", "Build Server", "Database", "Domain Controller", "ESX",
        "Fax", "File Server", "Finance", "Firewall", "Linux", "Log", "Mail Server", "PuTTY",
        "Remote Desktop", "Router", "SSH", "SharePoint", "Switch", "Tel", "Telnet",
        "Terminal Server", "Test Server", "Virtual Machine", "Web Server", "WiFi", "Windows",
        "Workstation", "mRemote", "mRemoteNG",
    ]

    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        guard !name.isEmpty else { return nil }
        if let cached = cache[name] { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        cache[name] = img
        return img
    }
}

// MARK: - Keychain

/// Master passwords remembered per file. Keychain, not UserDefaults: a plist is readable by
/// anything running as the user, which would defeat the point of a master password.
enum MasterPasswordKeychain {
    private static let service = "com.arsenij.MyRemote.masterPassword"

    private static func query(_ url: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: url.path]
    }

    static func password(for url: URL) -> String? {
        var q = query(url)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for url: URL) {
        SecItemDelete(query(url) as CFDictionary)
        var q = query(url)
        q[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }

    static func clear(for url: URL) {
        SecItemDelete(query(url) as CFDictionary)
    }
}

// MARK: - Alerts

@MainActor
enum Alerts {
    static func error(_ title: String, _ message: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }

    static func info(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }

    enum SaveChoice { case save, discard, cancel }

    static func askSaveChanges(fileName: String) -> SaveChoice {
        let a = NSAlert()
        a.messageText = L("Alert.UnsavedTitle", fileName)
        a.informativeText = L("Alert.UnsavedBody")
        a.addButton(withTitle: L("Common.Save"))
        a.addButton(withTitle: L("Common.Cancel"))
        a.addButton(withTitle: L("Alert.DontSave"))
        switch a.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertThirdButtonReturn: return .discard
        default: return .cancel
        }
    }

    static func confirm(_ title: String, _ message: String, destructiveButton: String) -> Bool {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = message
        let b = a.addButton(withTitle: destructiveButton)
        b.hasDestructiveAction = true
        a.addButton(withTitle: L("Common.Cancel"))
        return a.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Clipboard

enum Clipboard {
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
