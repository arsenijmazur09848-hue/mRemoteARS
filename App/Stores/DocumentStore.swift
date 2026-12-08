// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import AppKit
import Observation
import UniformTypeIdentifiers
import MRCore

/// The open confCons.xml: loading, saving, backups, autosave, the master password, and every
/// change to the tree. Views never mutate nodes directly — they go through here, so that
/// `revision` (the one value the tree depends on) is bumped exactly once per change.
@Observable
@MainActor
final class DocumentStore {
    private(set) var doc: ConfCons?
    private(set) var fileURL: URL?
    private(set) var isDirty = false
    /// Bumped on every change to the tree or to a node's attributes.
    private(set) var revision = 0
    /// Set while a file is open but its passwords (or, with full-file encryption, the whole
    /// tree) are behind a master password we have not been given yet.
    private(set) var lockedURL: URL?
    private(set) var masterPassword = MRNGCrypto.defaultPassword

    var hasCustomMasterPassword: Bool { masterPassword != MRNGCrypto.defaultPassword }
    var fileName: String { fileURL?.lastPathComponent ?? "" }

    /// Called after a file was opened or closed, so other state (expanded folders, selection,
    /// open tabs) can follow. Not observed — these are hooks, not state.
    enum DocumentEvent {
        /// A file was opened (possibly still locked) or closed.
        case changed
        /// The master password of the open file was just given; passwords can be read now.
        case unlocked
    }

    @ObservationIgnored private var documentObservers: [(DocumentEvent) -> Void] = []

    func addDocumentObserver(_ observer: @escaping (DocumentEvent) -> Void) {
        documentObservers.append(observer)
    }

    private func notifyDocumentChanged() {
        documentObservers.forEach { $0(.changed) }
    }

    @ObservationIgnored private var index: [String: MRNGNode] = [:]
    @ObservationIgnored private var fullFileLock: (protected: String, iterations: Int)?
    @ObservationIgnored private var lastChange = Date.distantPast
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    private let prefs = Preferences.shared

    init() {
        startAutosaveLoop()
    }

    // MARK: - Lookup

    func node(id: String?) -> MRNGNode? {
        guard let id else { return nil }
        return index[id]
    }

    var allConnections: [MRNGNode] {
        doc?.allNodes().filter { !$0.isContainer } ?? []
    }

    // MARK: - Open / new / close

    func openPanel() {
        guard confirmDiscardIfDirty() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml]
        panel.allowsMultipleSelection = false
        panel.message = L("File.OpenPrompt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url: url)
    }

    func newDocumentPanel() {
        guard confirmDiscardIfDirty() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.xml]
        panel.nameFieldStringValue = "confCons.xml"
        panel.message = L("File.NewPrompt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let empty = ConfCons.makeEmpty(), let xml = ConfConsSerializer.serialize(empty) else {
            Alerts.error(L("Error.SaveFailedTitle"), L("Error.EncryptionFailed"))
            return
        }
        do {
            try xml.write(to: url, atomically: true, encoding: .utf8)
            open(url: url)
        } catch {
            Alerts.error(L("Error.SaveFailedTitle"), error.localizedDescription)
        }
    }

    /// Open a file. `password` is tried for full-file encryption; nil means the default
    /// passphrase, then whatever the keychain remembers for this file.
    func open(url: URL, password: String? = nil) {
        let parsed: ConfCons
        do {
            parsed = try ConfConsParser.parse(fileURL: url, password: password ?? MRNGCrypto.defaultPassword)
        } catch ConfConsError.passwordRequired(let protected, let iterations) {
            if password == nil, let saved = MasterPasswordKeychain.password(for: url),
               MRNGCrypto.passwordIsCorrect(protectedBase64: protected, password: saved, iterations: iterations) {
                open(url: url, password: saved)
                return
            }
            reset()
            fileURL = url
            fullFileLock = (protected, iterations)
            lockedURL = url
            notifyDocumentChanged()
            return
        } catch {
            Alerts.error(L("Error.OpenFailedTitle"), L("Error.OpenFailedBody", url.lastPathComponent, "\(error)"))
            return
        }

        reset()
        doc = parsed
        fileURL = url
        rebuildIndex()
        prefs.lastOpenedFile = url.path
        NSDocumentController.shared.noteNewRecentDocumentURL(url)

        // Work out the passphrase: the public default, one in the keychain, or ask.
        masterPassword = password ?? MRNGCrypto.defaultPassword
        if password == nil, !parsed.protected.isEmpty,
           !MRNGCrypto.passwordIsCorrect(protectedBase64: parsed.protected, password: MRNGCrypto.defaultPassword,
                                         iterations: parsed.kdfIterations) {
            if let saved = MasterPasswordKeychain.password(for: url),
               MRNGCrypto.passwordIsCorrect(protectedBase64: parsed.protected, password: saved,
                                            iterations: parsed.kdfIterations) {
                masterPassword = saved
            } else {
                lockedURL = url
            }
        }
        // Ids repaired on load must reach the disk, or the next launch repairs them again
        // with different values.
        if parsed.repairedDuplicateIDs > 0 { markChanged() }
        notifyDocumentChanged()
    }

    /// Close the file, asking about unsaved changes. Returns false if the user cancelled.
    @discardableResult
    func close() -> Bool {
        guard confirmDiscardIfDirty() else { return false }
        if prefs.lastOpenedFile == fileURL?.path { prefs.lastOpenedFile = nil }
        reset()
        notifyDocumentChanged()
        return true
    }

    private func reset() {
        doc = nil
        fileURL = nil
        isDirty = false
        lockedURL = nil
        fullFileLock = nil
        masterPassword = MRNGCrypto.defaultPassword
        index = [:]
        revision &+= 1
    }

    /// True when it is fine to throw the current document away: nothing unsaved, the user
    /// saved, or the user chose not to.
    func confirmDiscardIfDirty() -> Bool {
        guard isDirty, doc != nil else { return true }
        switch Alerts.askSaveChanges(fileName: fileName) {
        case .save: return save()
        case .discard: return true
        case .cancel: return false
        }
    }

    /// The user chose to throw the changes away (window closing): don't ask again on quit.
    func forgetChanges() { isDirty = false }

    // MARK: - Save

    @discardableResult
    func save() -> Bool {
        guard let doc, let url = fileURL, lockedURL == nil else { return false }
        guard let xml = ConfConsSerializer.serialize(doc, password: masterPassword) else {
            Alerts.error(L("Error.SaveFailedTitle"), L("Error.EncryptionFailed"))
            return false
        }
        backUp(url)
        do {
            try xml.write(to: url, atomically: true, encoding: .utf8)
            isDirty = false
            return true
        } catch {
            Alerts.error(L("Error.SaveFailedTitle"), error.localizedDescription)
            return false
        }
    }

    /// One copy per save into backups/ next to the file; the newest N are kept. A count of 0
    /// stops new copies but never deletes the ones already there.
    private func backUp(_ url: URL) {
        let keep = prefs.backupKeepCount
        let fm = FileManager.default
        guard keep > 0, fm.fileExists(atPath: url.path) else { return }
        let dir = url.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let base = url.deletingPathExtension().lastPathComponent
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HHmmss"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        try? fm.copyItem(at: url, to: dir.appendingPathComponent("\(base)-\(fmt.string(from: Date())).xml"))

        // Only files matching our own naming are ever candidates for deletion.
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path),
              let re = try? NSRegularExpression(
                pattern: "^\(NSRegularExpression.escapedPattern(for: base))-\\d{4}-\\d{2}-\\d{2}_\\d{6}\\.xml$")
        else { return }
        let mine = names.filter { re.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
        for name in mine.sorted(by: >).dropFirst(keep) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// One loop for the app's lifetime: once a minute, save if autosave is on and the last
    /// unsaved change is older than the configured interval.
    private func startAutosaveLoop() {
        autosaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                let minutes = self.prefs.autosaveMinutes
                if minutes > 0, self.isDirty, self.lockedURL == nil,
                   Date().timeIntervalSince(self.lastChange) >= Double(minutes) * 60 {
                    self.save()
                }
            }
        }
    }

    // MARK: - Changes

    /// Record a change: the tree redraws once and the title shows the unsaved dot.
    private func markChanged(structural: Bool = false) {
        if structural { rebuildIndex() }
        isDirty = true
        lastChange = Date()
        revision &+= 1
    }

    private func rebuildIndex() {
        index = doc?.makeIndex() ?? [:]
    }

    /// Replace a node's attributes with an edited copy (from the editor).
    func apply(attributes: [String: String], to node: MRNGNode) {
        guard node.attributes != attributes else { return }
        node.attributes = attributes
        markChanged()
    }

    func setExpandedAttribute(_ node: MRNGNode, _ expanded: Bool) {
        // Only kept in memory: written with the next save, never marks the file dirty on
        // its own (mRemoteNG does the same).
        node.attributes["Expanded"] = expanded ? "true" : "false"
    }

    /// Where something new goes: into the selected folder, or next to the selected connection.
    func container(for selection: MRNGNode?) -> MRNGNode? {
        guard let selection else { return nil }
        return selection.isContainer ? selection : selection.parent
    }

    @discardableResult
    func addConnection(into parent: MRNGNode?) -> MRNGNode? {
        insert(MRNGNode.makeConnection(name: L("Node.NewConnection"), protocolType: "SSH2"), into: parent)
    }

    @discardableResult
    func addFolder(into parent: MRNGNode?) -> MRNGNode? {
        insert(MRNGNode.makeContainer(name: L("Node.NewFolder")), into: parent)
    }

    private func insert(_ node: MRNGNode, into parent: MRNGNode?, at index: Int? = nil) -> MRNGNode? {
        guard doc != nil else { return nil }
        if let parent {
            parent.addChild(node, at: index)
        } else {
            node.parent = nil
            let i = min(index ?? doc!.roots.count, doc!.roots.count)
            doc!.roots.insert(node, at: i)
        }
        markChanged(structural: true)
        return node
    }

    @discardableResult
    func duplicate(_ node: MRNGNode) -> MRNGNode? {
        let copy = node.deepCopy(name: L("Node.CopyName", node.name))
        return insert(copy, into: node.parent, at: position(of: node).map { $0 + 1 })
    }

    func delete(_ node: MRNGNode) {
        detach(node)
        markChanged(structural: true)
    }

    /// Move `node` into `newParent` (nil = top level) at `index` (nil = at the end).
    /// Refuses to put a folder inside itself.
    @discardableResult
    func move(_ node: MRNGNode, into newParent: MRNGNode?, at index: Int? = nil) -> Bool {
        guard doc != nil else { return false }
        if let newParent {
            guard newParent.isContainer, newParent !== node, !newParent.isDescendant(of: node) else { return false }
        }
        var target = index
        // Removing from the same parent shifts the later positions down by one.
        if let t = target, node.parent === newParent, let old = position(of: node), old < t { target = t - 1 }
        detach(node)
        _ = insert(node, into: newParent, at: target)
        return true
    }

    /// Move `node` right before `ref`, in ref's parent.
    func move(_ node: MRNGNode, before ref: MRNGNode) {
        guard node !== ref else { return }
        move(node, into: ref.parent, at: position(of: ref))
    }

    private func position(of node: MRNGNode) -> Int? {
        if let parent = node.parent { return parent.children.firstIndex { $0 === node } }
        return doc?.roots.firstIndex { $0 === node }
    }

    private func detach(_ node: MRNGNode) {
        if node.parent != nil {
            node.removeFromParent()
        } else {
            doc?.roots.removeAll { $0 === node }
        }
    }

    // MARK: - Passwords

    func decrypt(_ sealed: String) -> String {
        guard !sealed.isEmpty, let doc, lockedURL == nil else { return "" }
        return MRNGCrypto.decrypt(base64: sealed, password: masterPassword, iterations: doc.kdfIterations) ?? ""
    }

    /// Nil when there is nothing to encrypt or encryption failed — never "", which would
    /// silently overwrite a real password with none.
    func encrypt(_ plain: String) -> String? {
        guard !plain.isEmpty, let doc else { return nil }
        return MRNGCrypto.encrypt(plaintext: plain, password: masterPassword, iterations: doc.kdfIterations)
    }

    func password(for node: MRNGNode) -> String { decrypt(node.encryptedPassword) }

    /// Store a password on the node itself (not inherited), encrypted with the file's key.
    func setPassword(_ plain: String, for node: MRNGNode) {
        guard let sealed = encrypt(plain) else { return }
        var attrs = node.attributes
        attrs["Password"] = sealed
        attrs["InheritPassword"] = "false"
        apply(attributes: attrs, to: node)
    }

    /// Try to unlock with `candidate`. False if it is the wrong passphrase.
    @discardableResult
    func unlock(with candidate: String, remember: Bool) -> Bool {
        guard let url = lockedURL else { return false }
        if doc == nil, let lock = fullFileLock {
            guard MRNGCrypto.passwordIsCorrect(protectedBase64: lock.protected, password: candidate,
                                               iterations: lock.iterations) else { return false }
            if remember { MasterPasswordKeychain.save(candidate, for: url) }
            open(url: url, password: candidate)
            return doc != nil
        }
        guard let doc, MRNGCrypto.passwordIsCorrect(protectedBase64: doc.protected, password: candidate,
                                                    iterations: doc.kdfIterations) else { return false }
        masterPassword = candidate
        lockedURL = nil
        if remember { MasterPasswordKeychain.save(candidate, for: url) }
        revision &+= 1
        documentObservers.forEach { $0(.unlocked) }
        return true
    }

    /// Re-encrypt every stored password under a new passphrase. All or nothing: if any
    /// password does not decrypt with the current one, nothing changes. The default
    /// passphrase removes the protection. Returns an error message, or nil on success.
    func changeMasterPassword(to newPassword: String) -> String? {
        guard var doc else { return L("Master.NoFile") }
        let old = masterPassword
        guard old != newPassword else { return nil }
        let secretKeys = ["Password", "RDGatewayPassword", "VNCProxyPassword"]

        var converted: [(MRNGNode, String, String)] = []
        var unreadable = 0
        for node in doc.allNodes() {
            for key in secretKeys {
                guard let sealed = node.attributes[key], !sealed.isEmpty else { continue }
                guard let plain = MRNGCrypto.decrypt(base64: sealed, password: old, iterations: doc.kdfIterations) else {
                    unreadable += 1
                    continue
                }
                guard let resealed = MRNGCrypto.encrypt(plaintext: plain, password: newPassword,
                                                        iterations: doc.kdfIterations) else {
                    return L("Error.EncryptionFailed")
                }
                converted.append((node, key, resealed))
            }
        }
        guard unreadable == 0 else { return L("Master.Unreadable", unreadable) }
        guard let protectedBlob = MRNGCrypto.makeProtected(password: newPassword, iterations: doc.kdfIterations) else {
            return L("Error.EncryptionFailed")
        }
        for (node, key, value) in converted { node.attributes[key] = value }
        doc.protected = protectedBlob
        self.doc = doc
        masterPassword = newPassword
        if let url = fileURL {
            if newPassword == MRNGCrypto.defaultPassword { MasterPasswordKeychain.clear(for: url) }
            else { MasterPasswordKeychain.save(newPassword, for: url) }
        }
        markChanged()
        return nil
    }

    // MARK: - Import

    /// Import a Royal TS / Royal TSX document. Its tree is added at the top level; nothing
    /// reaches the disk until saved, so a bad import can be dropped by not saving.
    func importRoyalTSPanel() {
        guard doc != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true
        panel.message = L("Import.RoyalPrompt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let result = try RoyalTSImporter.load(fileURL: url)
            for root in result.roots { _ = insert(root, into: nil) }
            var body = L("Import.RoyalDone", result.connections, result.documentName)
            if result.passwordsNotImported > 0 {
                body += "\n\n" + L("Import.RoyalNoPasswords", result.passwordsNotImported)
            }
            if !result.skipped.isEmpty {
                let list = result.skipped.sorted { $0.key < $1.key }.map { "\($0.key) × \($0.value)" }
                body += "\n\n" + L("Import.RoyalSkipped", list.joined(separator: ", "))
            }
            Alerts.info(L("Import.RoyalTitle"), body)
        } catch {
            Alerts.error(L("Import.RoyalFailed"), error.localizedDescription)
        }
    }

    /// Import Microsoft .rdp files into `parent`. Nothing reaches the disk until saved.
    func importRDPFilesPanel(into parent: MRNGNode?) {
        guard doc != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "rdp") ?? .data]
        panel.allowsMultipleSelection = true
        panel.message = L("Import.RDPPrompt")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        var imported = 0
        var failed: [String] = []
        let urls = panel.urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        for url in urls {
            guard let data = try? Data(contentsOf: url),
                  let node = RDPFile.makeConnection(name: url.deletingPathExtension().lastPathComponent,
                                                    settings: RDPFile.parse(data: data)) else {
                failed.append(url.lastPathComponent)
                continue
            }
            _ = insert(node, into: parent)
            imported += 1
        }
        var body = L("Import.RDPDone", imported, urls.count)
        if !failed.isEmpty { body += "\n\n" + L("Import.RDPFailed") + "\n" + failed.joined(separator: "\n") }
        Alerts.info(L("Import.RDPTitle"), body)
    }
}
