// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import Foundation
import Observation

/// App-wide settings, stored in UserDefaults. @Observable: a view redraws only when a
/// setting it actually reads changes — not on every change to any setting.
@Observable
@MainActor
final class Preferences {
    static let shared = Preferences()

    private let defaults = UserDefaults.standard

    /// Show the protocol (SSH2 / RDP) at the end of each connection row.
    var showProtocol: Bool { didSet { defaults.set(showProtocol, forKey: Keys.showProtocol) } }
    /// Reopen the last file at launch.
    var reopenLastFile: Bool { didSet { defaults.set(reopenLastFile, forKey: Keys.reopenLastFile) } }
    /// Save automatically after this many minutes with unsaved changes; 0 = off.
    var autosaveMinutes: Int { didSet { defaults.set(autosaveMinutes, forKey: Keys.autosaveMinutes) } }
    /// Copies of the file kept in backups/ next to it, one per save; 0 = no backups.
    var backupKeepCount: Int { didSet { defaults.set(backupKeepCount, forKey: Keys.backupKeepCount) } }
    /// "system", "en" or "ru". Applied through AppleLanguages, so it needs a restart.
    var language: String {
        didSet {
            defaults.set(language, forKey: Keys.language)
            if language == "system" {
                defaults.removeObject(forKey: "AppleLanguages")
            } else {
                defaults.set([language], forKey: "AppleLanguages")
            }
        }
    }

    // MARK: Sessions and terminal

    /// Reopen the tabs that were open when the file was last used.
    var restoreSessions: Bool { didSet { defaults.set(restoreSessions, forKey: Keys.restoreSessions) } }
    /// Close a tab by itself when its ssh/sftp process ends.
    var closeTabOnExit: Bool { didSet { defaults.set(closeTabOnExit, forKey: Keys.closeTabOnExit) } }
    /// Let the remote shell rename the tab (OSC 0/2 titles such as "user@host:~").
    var titleFromTerminal: Bool { didSet { defaults.set(titleFromTerminal, forKey: Keys.titleFromTerminal) } }
    var terminalFontSize: Double { didSet { defaults.set(terminalFontSize, forKey: Keys.terminalFontSize) } }
    var terminalTheme: String { didSet { defaults.set(terminalTheme, forKey: Keys.terminalTheme) } }
    var scrollbackLines: Int { didSet { defaults.set(scrollbackLines, forKey: Keys.scrollbackLines) } }
    /// Option acts as Meta (Esc prefix) instead of typing layout characters.
    var optionAsMeta: Bool { didSet { defaults.set(optionAsMeta, forKey: Keys.optionAsMeta) } }
    /// PuTTY style: selecting text copies it, right click pastes.
    var copyOnSelect: Bool { didSet { defaults.set(copyOnSelect, forKey: Keys.copyOnSelect) } }

    // MARK: RDP

    /// Which Command key acts as Ctrl in RDP sessions: "both", "left", "right" or "none".
    var rdpCommandAsCtrl: String { didSet { defaults.set(rdpCommandAsCtrl, forKey: Keys.rdpCommandAsCtrl) } }
    /// Option sends Alt to Windows (otherwise Option only types layout characters).
    var rdpOptionAsAlt: Bool { didSet { defaults.set(rdpOptionAsAlt, forKey: Keys.rdpOptionAsAlt) } }
    /// Desktop in Retina pixels (sharp) instead of points (half the data, larger UI).
    var rdpRetina: Bool { didSet { defaults.set(rdpRetina, forKey: Keys.rdpRetina) } }
    /// Files copied in Windows up to this many MB go to the Mac clipboard by themselves
    /// (⌘V in Finder works); 0 = only with the button.
    var rdpClipboardFilesLimitMB: Int {
        didSet { defaults.set(rdpClipboardFilesLimitMB, forKey: Keys.rdpClipboardFilesLimitMB) }
    }
    /// Default folder shared with sessions whose connection has "Share a folder" on.
    var rdpSharedFolder: String { didSet { defaults.set(rdpSharedFolder, forKey: Keys.rdpSharedFolder) } }

    // MARK: External tools

    var externalTools: [ExternalTool] {
        didSet {
            if let data = try? JSONEncoder().encode(externalTools) { defaults.set(data, forKey: Keys.externalTools) }
        }
    }

    /// The tool an mRemoteNG "external application" connection names, matched by name
    /// ignoring case, as mRemoteNG does.
    func externalTool(named name: String) -> ExternalTool? {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return nil }
        return externalTools.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    func zoomTerminal(_ delta: Double) {
        terminalFontSize = min(32, max(8, terminalFontSize + delta))
    }

    /// Path of the file open when the app was last used.
    var lastOpenedFile: String? {
        get { defaults.string(forKey: Keys.lastOpenedFile) }
        set { defaults.set(newValue, forKey: Keys.lastOpenedFile) }
    }

    private enum Keys {
        static let showProtocol = "showProtocol"
        static let reopenLastFile = "reopenLastFile"
        static let autosaveMinutes = "autosaveMinutes"
        static let backupKeepCount = "backupKeepCount"
        static let language = "language"
        static let lastOpenedFile = "lastOpenedFile"
        static let restoreSessions = "restoreSessions"
        static let closeTabOnExit = "closeTabOnExit"
        static let titleFromTerminal = "titleFromTerminal"
        static let terminalFontSize = "terminalFontSize"
        static let terminalTheme = "terminalTheme"
        static let scrollbackLines = "scrollbackLines"
        static let optionAsMeta = "optionAsMeta"
        static let copyOnSelect = "copyOnSelect"
        static let rdpCommandAsCtrl = "rdpCommandAsCtrl"
        static let rdpOptionAsAlt = "rdpOptionAsAlt"
        static let rdpRetina = "rdpRetina"
        static let rdpClipboardFilesLimitMB = "rdpClipboardFilesLimitMB"
        static let rdpSharedFolder = "rdpSharedFolder"
        static let externalTools = "externalTools"
    }

    private init() {
        defaults.register(defaults: [
            Keys.showProtocol: true,
            Keys.reopenLastFile: true,
            Keys.autosaveMinutes: 0,
            Keys.backupKeepCount: 10,
            Keys.language: "system",
            Keys.restoreSessions: true,
            Keys.closeTabOnExit: false,
            Keys.titleFromTerminal: false,
            Keys.terminalFontSize: 13.0,
            Keys.terminalTheme: "Default",
            Keys.scrollbackLines: 10_000,
            Keys.optionAsMeta: false,
            Keys.copyOnSelect: true,
            Keys.rdpCommandAsCtrl: "both",
            Keys.rdpOptionAsAlt: true,
            Keys.rdpRetina: true,
            Keys.rdpClipboardFilesLimitMB: 500,
            Keys.rdpSharedFolder: "",
        ])
        showProtocol = defaults.bool(forKey: Keys.showProtocol)
        reopenLastFile = defaults.bool(forKey: Keys.reopenLastFile)
        autosaveMinutes = defaults.integer(forKey: Keys.autosaveMinutes)
        backupKeepCount = defaults.integer(forKey: Keys.backupKeepCount)
        language = defaults.string(forKey: Keys.language) ?? "system"
        restoreSessions = defaults.bool(forKey: Keys.restoreSessions)
        closeTabOnExit = defaults.bool(forKey: Keys.closeTabOnExit)
        titleFromTerminal = defaults.bool(forKey: Keys.titleFromTerminal)
        terminalFontSize = defaults.double(forKey: Keys.terminalFontSize)
        terminalTheme = defaults.string(forKey: Keys.terminalTheme) ?? "Default"
        scrollbackLines = defaults.integer(forKey: Keys.scrollbackLines)
        optionAsMeta = defaults.bool(forKey: Keys.optionAsMeta)
        copyOnSelect = defaults.bool(forKey: Keys.copyOnSelect)
        rdpCommandAsCtrl = defaults.string(forKey: Keys.rdpCommandAsCtrl) ?? "both"
        rdpOptionAsAlt = defaults.bool(forKey: Keys.rdpOptionAsAlt)
        rdpRetina = defaults.bool(forKey: Keys.rdpRetina)
        rdpClipboardFilesLimitMB = defaults.integer(forKey: Keys.rdpClipboardFilesLimitMB)
        rdpSharedFolder = defaults.string(forKey: Keys.rdpSharedFolder) ?? ""
        if let data = defaults.data(forKey: Keys.externalTools),
           let tools = try? JSONDecoder().decode([ExternalTool].self, from: data) {
            externalTools = tools
        } else {
            externalTools = ExternalTool.defaults
        }
    }
}
