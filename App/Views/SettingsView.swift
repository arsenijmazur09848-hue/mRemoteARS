// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI

struct SettingsView: View {
    @Environment(Preferences.self) private var prefs
    @State private var languageChanged = false

    var body: some View {
        @Bindable var prefs = prefs
        Form {
            Section(L("Settings.General")) {
                Picker(L("Settings.Language"), selection: $prefs.language) {
                    Text(L("Settings.LanguageSystem")).tag("system")
                    Text("English").tag("en")
                    Text("Русский").tag("ru")
                }
                .onChange(of: prefs.language) { languageChanged = true }
                if languageChanged {
                    Text(L("Settings.LanguageRestart")).font(.callout).foregroundStyle(.secondary)
                }
                Toggle(L("Settings.ReopenLast"), isOn: $prefs.reopenLastFile)
                Toggle(L("Settings.ShowProtocol"), isOn: $prefs.showProtocol)
            }
            Section(L("Settings.Sessions")) {
                Toggle(L("Settings.RestoreSessions"), isOn: $prefs.restoreSessions)
                Toggle(L("Settings.CloseTabOnExit"), isOn: $prefs.closeTabOnExit)
                Toggle(L("Settings.TitleFromTerminal"), isOn: $prefs.titleFromTerminal)
            }
            Section(L("Settings.Terminal")) {
                Picker(L("Settings.Theme"), selection: $prefs.terminalTheme) {
                    ForEach(TerminalThemes.names, id: \.self) { name in
                        Text(name == "Default" ? L("Settings.ThemeDefault") : name).tag(name)
                    }
                }
                Stepper(value: $prefs.terminalFontSize, in: 8...32, step: 1) {
                    Text(L("Settings.FontSize", Int(prefs.terminalFontSize)))
                }
                Stepper(value: $prefs.scrollbackLines, in: 1_000...100_000, step: 1_000) {
                    Text(L("Settings.Scrollback", prefs.scrollbackLines))
                }
                Toggle(L("Settings.CopyOnSelect"), isOn: $prefs.copyOnSelect)
                Toggle(L("Settings.OptionAsMeta"), isOn: $prefs.optionAsMeta)
            }
            Section(L("Settings.Saving")) {
                Stepper(value: $prefs.autosaveMinutes, in: 0...120) {
                    Text(prefs.autosaveMinutes == 0
                         ? L("Settings.AutosaveOff") : L("Settings.AutosaveEvery", prefs.autosaveMinutes))
                }
                Stepper(value: $prefs.backupKeepCount, in: 0...100) {
                    Text(prefs.backupKeepCount == 0
                         ? L("Settings.BackupsOff") : L("Settings.BackupsKeep", prefs.backupKeepCount))
                }
                Text(L("Settings.BackupsHint")).font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
