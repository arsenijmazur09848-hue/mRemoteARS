// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI
import MRCore

/// Edits a copy of the node's attributes; nothing touches the document until Save, so
/// Cancel really cancels.
struct ConnectionEditor: View {
    @Environment(\.dismiss) private var dismiss
    let node: MRNGNode
    let store: DocumentStore

    @State private var attrs: [String: String]
    @State private var password: String
    @State private var passwordEdited = false
    @State private var gatewayPassword: String
    @State private var gatewayPasswordEdited = false
    @State private var revealPasswords = false

    init(node: MRNGNode, store: DocumentStore) {
        self.node = node
        self.store = store
        _attrs = State(initialValue: node.attributes)
        _password = State(initialValue: store.decrypt(node.attributes["Password"] ?? ""))
        _gatewayPassword = State(initialValue: store.decrypt(node.attributes["RDGatewayPassword"] ?? ""))
    }

    private var isFolder: Bool { node.isContainer }
    private var hasParent: Bool { node.parent != nil }
    private var locked: Bool { store.lockedURL != nil }

    /// The protocol in effect with the edits so far (own value or the folder's).
    private var effectiveProtocol: String {
        inherits("InheritProtocol") ? parentValue("Protocol", "InheritProtocol") : (attrs["Protocol"] ?? "RDP")
    }
    private var isSSH: Bool { ConnectionKind(protocolType: effectiveProtocol) == .ssh }
    private var isRDP: Bool { ConnectionKind(protocolType: effectiveProtocol) == .rdp }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                generalSection
                connectionSection
                credentialsSection
                if (isRDP || isSSH) && !isFolder { wakeSection }
                if isRDP || isFolder { rdpSection }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if isFolder {
                    Text(L("Editor.FolderHint")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Common.Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Common.Save")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled((attrs["Name"] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(14)
        }
        .frame(width: 560, height: 640)
    }

    // MARK: - Sections

    @State private var lookingUpMAC = false
    @State private var macLookupFailed = false

    private var wakeSection: some View {
        Section {
            HStack {
                TextField(L("Wake.MAC"), text: text(MRNGNode.wakeMACAttribute), prompt: Text("AA:BB:CC:DD:EE:FF"))
                Button(L("Wake.Detect")) { detectMAC() }
                    .disabled(lookingUpMAC || (attrs["Hostname"] ?? "").isEmpty)
                    .help(L("Wake.DetectHelp"))
            }
            if lookingUpMAC {
                Text(L("Wake.Detecting")).font(.callout).foregroundStyle(.secondary)
            } else if macLookupFailed {
                Text(L("Wake.DetectFailed")).font(.callout).foregroundStyle(.orange)
            } else if let mac = attrs[MRNGNode.wakeMACAttribute], !mac.isEmpty, WakeOnLAN.parseMAC(mac) == nil {
                Text(L("Wake.BadMAC")).font(.callout).foregroundStyle(.red)
            }
            TextField(L("Wake.Broadcast"), text: text(MRNGNode.wakeBroadcastAttribute),
                      prompt: Text(WakeOnLAN.defaultBroadcast))
            Toggle(L("Wake.OnConnect"), isOn: Binding(
                get: { attrs[MRNGNode.wakeOnConnectAttribute] == "True" },
                set: { attrs[MRNGNode.wakeOnConnectAttribute] = $0 ? "True" : "False" }))
                .disabled(WakeOnLAN.parseMAC(attrs[MRNGNode.wakeMACAttribute] ?? "") == nil)
        } header: {
            Text("Wake-on-LAN")
        } footer: {
            Text(L("Wake.Footer")).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Reads the MAC from the Mac's ARP table: the machine must be on and on this network.
    private func detectMAC() {
        let host = (attrs["Hostname"] ?? "").trimmingCharacters(in: .whitespaces)
        let port = Int(attrs["Port"] ?? "") ?? node.port
        lookingUpMAC = true
        macLookupFailed = false
        Task {
            _ = await WakeOnLAN.isListening(host: host, port: port, timeout: 2)   // fills the ARP cache
            let mac = await Task.detached { WakeOnLAN.lookupMAC(host: host) }.value
            lookingUpMAC = false
            if let mac { attrs[MRNGNode.wakeMACAttribute] = mac } else { macLookupFailed = true }
        }
    }

    private var generalSection: some View {
        Section(L(isFolder ? "Editor.Folder" : "Editor.General")) {
            TextField(L("Editor.Name"), text: text("Name"))
            TextField(L("Editor.Description"), text: text("Descr"), axis: .vertical)
                .lineLimit(1...4)
            inheritable(L("Editor.Icon"), "Icon", "InheritIcon") {
                Picker("", selection: text("Icon")) {
                    ForEach(options(IconLibrary.names, current: attrs["Icon"]), id: \.self) { name in
                        HStack {
                            if let img = IconLibrary.image(name) { Image(nsImage: img) }
                            Text(name)
                        }
                        .tag(name)
                    }
                }
                .labelsHidden()
            }
            inheritable(L("Editor.Panel"), "Panel", "InheritPanel") {
                TextField("", text: text("Panel")).labelsHidden()
            }
        }
    }

    private var connectionSection: some View {
        Section(L("Editor.Connection")) {
            inheritable(L("Editor.Protocol"), "Protocol", "InheritProtocol") {
                Picker("", selection: protocolBinding) {
                    ForEach(options(["SSH2", "SSH1", "RDP", "IntApp"], current: attrs["Protocol"]), id: \.self) { p in
                        Text(protocolLabel(p)).tag(p)
                    }
                }
                .labelsHidden()
            }
            if effectiveProtocol == "IntApp" && !isFolder {
                Picker(L("Editor.Tool"), selection: text("ExtApp")) {
                    Text(L("Editor.ToolNone")).tag("")
                    ForEach(options(Preferences.shared.externalTools.map(\.name), current: attrs["ExtApp"]),
                            id: \.self) { Text($0).tag($0) }
                }
            }
            if !isFolder {
                TextField(L("Editor.Host"), text: text("Hostname"))
            }
            inheritable(L("Editor.Port"), "Port", "InheritPort") {
                TextField("", text: text("Port")).labelsHidden()
            }
            if isSSH && !isFolder {
                Picker(L("Editor.JumpHost"), selection: text(MRNGNode.jumpConnectionAttribute)) {
                    Text(L("Editor.JumpNone")).tag("")
                    ForEach(jumpCandidates, id: \.id) { n in
                        Text(n.folderPath.isEmpty ? n.name : n.folderPath.joined(separator: " › ") + " › " + n.name)
                            .tag(n.id)
                    }
                }
            }
        }
    }

    private var credentialsSection: some View {
        Section(L("Editor.Credentials")) {
            inheritable(L("Editor.Username"), "Username", "InheritUsername") {
                TextField("", text: text("Username")).labelsHidden()
            }
            if isRDP || isFolder {
                inheritable(L("Editor.Domain"), "Domain", "InheritDomain") {
                    TextField("", text: text("Domain")).labelsHidden()
                }
            }
            inheritable(L("Editor.Password"), "Password", "InheritPassword", secret: true) {
                secretField($password, edited: $passwordEdited)
            }
        }
    }

    private var rdpSection: some View {
        Section(L("Editor.RDP")) {
            inheritable(L("Editor.Resolution"), "Resolution", "InheritResolution") {
                Picker("", selection: text("Resolution")) {
                    ForEach(options(Self.resolutions.map(\.0), current: attrs["Resolution"]), id: \.self) { v in
                        Text(Self.resolutions.first { $0.0 == v }.map { L($0.1) } ?? v).tag(v)
                    }
                }
                .labelsHidden()
            }
            inheritable(L("Editor.AutoResize"), "AutomaticResize", "InheritAutomaticResize") {
                Toggle("", isOn: flag("AutomaticResize")).labelsHidden()
            }
            inheritable(L("Editor.ShareFolder"), "RedirectDiskDrives", "InheritRedirectDiskDrives") {
                Toggle("", isOn: diskDrivesBinding).labelsHidden()
            }
            inheritable(L("Editor.Gateway"), "RDGatewayUsageMethod", "InheritRDGatewayUsageMethod") {
                Picker("", selection: text("RDGatewayUsageMethod")) {
                    Text(L("Editor.Gateway.Never")).tag("Never")
                    Text(L("Editor.Gateway.Always")).tag("Always")
                    Text(L("Editor.Gateway.Detect")).tag("Detect")
                }
                .labelsHidden()
            }
            if (attrs["RDGatewayUsageMethod"] ?? "Never") != "Never" || inherits("InheritRDGatewayUsageMethod") {
                inheritable(L("Editor.GatewayHost"), "RDGatewayHostname", "InheritRDGatewayHostname") {
                    TextField("", text: text("RDGatewayHostname")).labelsHidden()
                }
                inheritable(L("Editor.GatewayCredentials"), "RDGatewayUseConnectionCredentials",
                            "InheritRDGatewayUseConnectionCredentials") {
                    Picker("", selection: text("RDGatewayUseConnectionCredentials")) {
                        Text(L("Editor.Gateway.Same")).tag("Yes")
                        Text(L("Editor.Gateway.Separate")).tag("No")
                    }
                    .labelsHidden()
                }
                if (attrs["RDGatewayUseConnectionCredentials"] ?? "Yes") == "No" {
                    inheritable(L("Editor.GatewayUser"), "RDGatewayUsername", "InheritRDGatewayUsername") {
                        TextField("", text: text("RDGatewayUsername")).labelsHidden()
                    }
                    inheritable(L("Editor.GatewayPassword"), "RDGatewayPassword", "InheritRDGatewayPassword",
                                secret: true) {
                        secretField($gatewayPassword, edited: $gatewayPasswordEdited)
                    }
                }
            }
        }
    }

    static let resolutions: [(String, String)] = [
        ("FitToWindow", "Editor.Res.Fit"), ("SmartSize", "Editor.Res.Smart"), ("Fullscreen", "Editor.Res.Full"),
        ("Res1280x720", "1280 × 720"), ("Res1366x768", "1366 × 768"), ("Res1600x900", "1600 × 900"),
        ("Res1920x1080", "1920 × 1080"), ("Res2560x1440", "2560 × 1440"),
    ]

    // MARK: - Building blocks

    /// A field with an "Inherit" checkbox. While inheriting, it shows the folder's value
    /// greyed out instead of the editor.
    @ViewBuilder
    private func inheritable<Field: View>(_ label: String, _ key: String, _ inheritKey: String,
                                          secret: Bool = false,
                                          @ViewBuilder field: () -> Field) -> some View {
        LabeledContent(label) {
            HStack(spacing: 10) {
                if inherits(inheritKey) {
                    let value = parentValue(key, inheritKey)
                    Text(secret ? (value.isEmpty ? "—" : "••••••") : (value.isEmpty ? "—" : value))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    field()
                }
                if hasParent {
                    Toggle(L("Editor.Inherit"), isOn: flag(inheritKey))
                        .toggleStyle(.checkbox)
                        .fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private func secretField(_ value: Binding<String>, edited: Binding<Bool>) -> some View {
        if locked {
            Text(L("Detail.Locked")).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            let binding = Binding<String>(
                get: { value.wrappedValue },
                set: { value.wrappedValue = $0; edited.wrappedValue = true })
            HStack(spacing: 6) {
                if revealPasswords {
                    TextField("", text: binding).labelsHidden()
                } else {
                    SecureField("", text: binding).labelsHidden()
                }
                Button { revealPasswords.toggle() } label: {
                    Image(systemName: revealPasswords ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(L("Editor.ShowPassword"))
            }
        }
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { attrs[key] ?? "" }, set: { attrs[key] = $0 })
    }

    private func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { attrs[key] == "true" },
                set: { attrs[key] = $0 ? "true" : "false" })
    }

    /// The attribute changed meaning in mRemoteNG: schema 2.6/2.7 write "true"/"false",
    /// 2.8+ write the RDPDiskDrives enum (None/Local/All/Custom). Write what the file's own
    /// schema expects.
    private var diskDrivesBinding: Binding<Bool> {
        Binding(get: { ["true", "All", "Local", "Custom"].contains(attrs["RedirectDiskDrives"] ?? "") },
                set: { on in
                    let version = Double(store.doc?.confVersion ?? "2.6") ?? 2.6
                    if version >= 2.8 {
                        attrs["RedirectDiskDrives"] = on ? "Custom" : "None"
                    } else {
                        attrs["RedirectDiskDrives"] = on ? "true" : "false"
                    }
                })
    }

    /// Changing the protocol moves the port to the new protocol's default, unless the user
    /// had typed a non-default port.
    private var protocolBinding: Binding<String> {
        Binding(get: { attrs["Protocol"] ?? "RDP" }, set: { new in
            let old = attrs["Protocol"] ?? "RDP"
            attrs["Protocol"] = new
            if (attrs["Port"] ?? "") == Self.defaultPort(old) || (attrs["Port"] ?? "").isEmpty {
                attrs["Port"] = Self.defaultPort(new)
            }
        })
    }

    private func protocolLabel(_ p: String) -> String {
        switch ConnectionKind(protocolType: p) {
        case .externalApp: return L("Editor.ProtocolTool")
        case .unsupported: return L("Detail.Unsupported", p)
        default: return p
        }
    }

    private static func defaultPort(_ proto: String) -> String {
        switch proto {
        case "SSH1", "SSH2": return "22"
        case "RDP": return "3389"
        default: return ""
        }
    }

    private func inherits(_ inheritKey: String) -> Bool {
        hasParent && attrs[inheritKey] == "true"
    }

    private func parentValue(_ key: String, _ inheritKey: String) -> String {
        node.parent?.resolved(key, inheritKey: inheritKey) ?? ""
    }

    /// The listed values, plus the current one if the file holds something else, so a
    /// picker never shows a blank selection or silently changes the value.
    private func options(_ list: [String], current: String?) -> [String] {
        guard let current, !current.isEmpty, !list.contains(current) else { return list }
        return list + [current]
    }

    private var jumpCandidates: [MRNGNode] {
        store.allConnections.filter { $0.kind == .ssh && $0 !== node }
    }

    // MARK: - Save

    private func save() {
        var out = attrs
        out["Name"] = (out["Name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        out["Hostname"] = (out["Hostname"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        out["Port"] = (out["Port"] ?? "").filter(\.isNumber)
        if passwordEdited && !locked {
            out["Password"] = password.isEmpty ? "" : (store.encrypt(password) ?? node.attributes["Password"] ?? "")
        }
        if gatewayPasswordEdited && !locked {
            out["RDGatewayPassword"] = gatewayPassword.isEmpty
                ? "" : (store.encrypt(gatewayPassword) ?? node.attributes["RDGatewayPassword"] ?? "")
        }
        store.apply(attributes: out, to: node)
        dismiss()
    }
}
