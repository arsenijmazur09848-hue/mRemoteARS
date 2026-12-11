// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI
import AppKit

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label(L("Settings.General"), systemImage: "gearshape") }
            SessionSettings()
                .tabItem { Label(L("Settings.Sessions"), systemImage: "terminal") }
            ToolsSettings()
                .tabItem { Label(L("Settings.Tools"), systemImage: "hammer") }
        }
        .frame(width: 520)
    }
}

private struct GeneralSettings: View {
    @Environment(Preferences.self) private var prefs
    @State private var languageChanged = false

    var body: some View {
        @Bindable var prefs = prefs
        Form {
            Section {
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
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SessionSettings: View {
    @Environment(Preferences.self) private var prefs

    var body: some View {
        @Bindable var prefs = prefs
        Form {
            Section {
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
            Section(L("Settings.RDP")) {
                Picker(L("Settings.CommandAsCtrl"), selection: $prefs.rdpCommandAsCtrl) {
                    Text(L("Settings.CmdBoth")).tag("both")
                    Text(L("Settings.CmdLeft")).tag("left")
                    Text(L("Settings.CmdRight")).tag("right")
                    Text(L("Settings.CmdNone")).tag("none")
                }
                Toggle(L("Settings.OptionAsAlt"), isOn: $prefs.rdpOptionAsAlt)
                Toggle(L("Settings.Retina"), isOn: $prefs.rdpRetina)
                LabeledContent(L("Settings.SharedFolder")) {
                    HStack {
                        Text(prefs.rdpSharedFolder.isEmpty
                             ? "—" : (prefs.rdpSharedFolder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button(L("Settings.Choose")) {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            if panel.runModal() == .OK, let url = panel.url { prefs.rdpSharedFolder = url.path }
                        }
                        if !prefs.rdpSharedFolder.isEmpty {
                            Button(L("Settings.Clear")) { prefs.rdpSharedFolder = "" }
                        }
                    }
                }
                Text(L("Settings.SharedFolderHint")).font(.callout).foregroundStyle(.secondary)
                Picker(L("Settings.ClipboardFiles"), selection: $prefs.rdpClipboardFilesLimitMB) {
                    Text(L("Settings.ClipboardFilesOff")).tag(0)
                    ForEach([100, 500, 2048], id: \.self) { mb in
                        Text(L("Settings.ClipboardFilesUpTo",
                               ByteCountFormatter.string(fromByteCount: Int64(mb) << 20, countStyle: .binary)))
                            .tag(mb)
                    }
                }
                Text(L("Settings.ClipboardFilesHint")).font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ToolsSettings: View {
    @Environment(Preferences.self) private var prefs

    var body: some View {
        @Bindable var prefs = prefs
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Settings.ToolsHint"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($prefs.externalTools) { $tool in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField(L("Settings.ToolName"), text: $tool.name)
                                .textFieldStyle(.roundedBorder)
                            Button(role: .destructive) {
                                prefs.externalTools.removeAll { $0.id == tool.id }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help(L("Common.Delete"))
                        }
                        TextField(L("Settings.ToolCommand"), text: $tool.commandLine)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                    }
                    .padding(.vertical, 4)
                }
            }
            .frame(minHeight: 260)
            HStack {
                Button {
                    prefs.externalTools.append(ExternalTool(name: L("Settings.ToolNew"), commandLine: ""))
                } label: {
                    Label(L("Settings.ToolAdd"), systemImage: "plus")
                }
                Spacer()
                Button(L("Settings.ToolsReset")) { prefs.externalTools = ExternalTool.defaults }
            }
        }
        .padding(20)
    }
}
