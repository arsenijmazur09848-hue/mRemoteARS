// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — based on mRemoteNXT, Copyright (c) 2026 Razvan Cremenescu
// Modifications Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import AppKit
import SwiftTerm

/// The terminal of one ssh/sftp tab: the SwiftTerm view and the process in it. Created when
/// the tab opens and kept until it closes, whether or not it is on screen — the window only
/// ever holds the active tab's view.
@MainActor
final class TerminalSession {
    let view: ARSTerminalView
    private let delegate: Delegate

    init(launch: SSHLaunchInfo, onTitle: @escaping (String) -> Void, onExit: @escaping (Int32?) -> Void) {
        view = ARSTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        delegate = Delegate(onTitle: onTitle, onExit: onExit)
        configure()

        // Armed before the process starts: ssh can ask within milliseconds.
        view.armPasswordPrompts(launch.hops.map { ($0.host, $0.password) } + [(launch.host, launch.password)])

        let target = launch.user.isEmpty ? launch.host : "\(launch.user)@\(launch.host)"
        let common = jumpArgs(launch.hops) + [
            "-o", "UserKnownHostsFile=\(Self.knownHostsPath)",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ServerAliveInterval=30",
        ]
        let executable: String
        let args: [String]
        switch launch.kind {
        case .sftp:
            // sftp spells the port with a capital -P.
            executable = "/usr/bin/sftp"
            args = ["-P", "\(launch.port)"] + common + [target]
        default:
            executable = "/usr/bin/ssh"
            args = ["-p", "\(launch.port)"] + common + [target]
        }
        // A GUI app starts in "/", where nothing can be written: sftp's "get" failed there.
        // sftp works in Downloads (get/put use it), ssh in the home folder.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? home
        let cwd = launch.kind == .sftp ? downloads : home
        view.startProcess(executable: executable, args: args, environment: Self.environment, execName: nil,
                          currentDirectory: cwd.path)
    }

    /// An External Tool: its expanded command line through /bin/sh. The password, when the
    /// tool uses it, travels in the environment, never on the command line.
    init(toolCommand: String, password: String,
         onTitle: @escaping (String) -> Void, onExit: @escaping (Int32?) -> Void) {
        view = ARSTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        delegate = Delegate(onTitle: onTitle, onExit: onExit)
        configure()
        var env = Self.environment
        if !password.isEmpty { env.append("\(ToolMacros.passwordVariable)=\(password)") }
        view.startProcess(executable: "/bin/sh", args: ["-lc", toolCommand], environment: env, execName: nil,
                          currentDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    private func configure() {
        let prefs = Preferences.shared
        view.processDelegate = delegate
        apply(fontSize: prefs.terminalFontSize, theme: prefs.terminalTheme,
              scrollback: prefs.scrollbackLines, optionAsMeta: prefs.optionAsMeta,
              copyOnSelect: prefs.copyOnSelect)
    }

    /// Settings that can change while the tab is open. Cheap when nothing changed.
    func apply(fontSize: Double, theme: String, scrollback: Int, optionAsMeta: Bool, copyOnSelect: Bool) {
        if view.font.pointSize != CGFloat(fontSize) {
            view.font = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        }
        if view.appliedTheme != theme {
            TerminalThemes.apply(theme, to: view)
            view.appliedTheme = theme
        }
        // changeScrollback keeps existing content; setting options.scrollback does not stick.
        let lines = max(500, scrollback)
        if view.appliedScrollback != lines {
            view.getTerminal().changeScrollback(lines)
            view.appliedScrollback = lines
        }
        view.optionAsMetaKey = optionAsMeta
        view.copyOnSelect = copyOnSelect
    }

    /// Hang up: SIGHUP is what a closed terminal sends, and ssh exits cleanly on it.
    func terminate() {
        guard let process = view.process, process.running else { return }
        kill(process.shellPid, SIGHUP)
    }

    /// `-J hop,hop` for a chain of jump hosts; no passwords here, those are typed into the
    /// terminal one machine at a time.
    private func jumpArgs(_ hops: [JumpHop]) -> [String] {
        hops.isEmpty ? [] : ["-J", hops.map(\.spec).joined(separator: ",")]
    }

    /// SwiftTerm's terminal environment plus the ssh agent socket, so keys loaded into the
    /// agent (and the macOS keychain) work as they do in Terminal.app.
    private static var environment: [String] {
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        if let sock = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] {
            env.append("SSH_AUTH_SOCK=\(sock)")
        }
        return env
    }

    /// Our own known_hosts, so first connections can be accepted automatically without
    /// touching ~/.ssh/known_hosts. A changed host key is still refused.
    static var knownHostsPath: String {
        let fm = FileManager.default
        let base = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? URL(fileURLWithPath: NSHomeDirectory()))
            .appendingPathComponent("mRemoteARS", isDirectory: true)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("known_hosts").path
    }

    /// Separate object: the view must not be its own processDelegate (SwiftTerm forwards
    /// some calls to it, which would recurse).
    /// SwiftTerm calls it on the main queue; the callbacks hop there explicitly anyway.
    private final class Delegate: NSObject, LocalProcessTerminalViewDelegate, @unchecked Sendable {
        let onTitle: (String) -> Void
        let onExit: (Int32?) -> Void

        init(onTitle: @escaping (String) -> Void, onExit: @escaping (Int32?) -> Void) {
            self.onTitle = onTitle
            self.onExit = onExit
        }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
            DispatchQueue.main.async { self.onTitle(title) }
        }

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            DispatchQueue.main.async { self.onExit(exitCode) }
        }
    }
}

/// SwiftTerm's terminal with PuTTY habits and a few fixes:
/// copy on select, right-click paste, paste with CR line endings, the wheel working in
/// full-screen programs (mc, less, vim), Shift to select past mouse reporting, Option+arrows
/// as word motion, auto-scroll while drag-selecting, and answering the password prompt.
///
/// SwiftTerm's mouse and key handlers are `public`, not `open`, so they are reached with
/// local event monitors. Every monitor checks that the event is for this view's window —
/// a tab that is not on screen has no window and ignores everything.
final class ARSTerminalView: LocalProcessTerminalView {
    var copyOnSelect = true
    var appliedTheme: String?
    var appliedScrollback: Int?

    private var monitors: [Any] = []
    private var autoScrollTimer: Timer?
    private var lastDragLocation: NSPoint?
    private var autoScrollLines = 0
    private var preciseScrollRemainder: CGFloat = 0
    private var shiftSelecting = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        installMonitors()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installMonitors()
    }

    deinit {
        autoScrollTimer?.invalidate()
        monitors.forEach { NSEvent.removeMonitor($0) }
    }

    private func isMine(_ event: NSEvent) -> Bool {
        window != nil && event.window === window
    }

    private func isInside(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    // MARK: - Password prompt
    //
    // ssh reads the password from the terminal on purpose. This view owns the terminal, so it
    // can do what sshpass does from outside: watch for the prompt and type the password —
    // without a second program and without the password ever leaving this process.

    private struct PendingAnswer { let host: String; let password: String }
    private var pendingAnswers: [PendingAnswer] = []
    private var promptDeadline: Date?
    private var recentOutput = ""
    private var answeredHosts: [String] = []

    /// Passwords owed for one connection attempt, in the order ssh asks: jump hosts, then
    /// the target. Machines without a password are left out (they use keys and never ask).
    func armPasswordPrompts(_ answers: [(host: String, password: String)]) {
        recentOutput = ""
        answeredHosts = []
        pendingAnswers = answers.filter { !$0.password.isEmpty }.map { PendingAnswer(host: $0.host, password: $0.password) }
        promptDeadline = pendingAnswers.isEmpty ? nil : Date().addingTimeInterval(15)
    }

    /// Stop watching for good: queue empty, the user typed something, or a prompt could not
    /// be matched to a machine with confidence. Keeps a later `sudo` from getting the password.
    func disarmPasswordPrompt() {
        pendingAnswers = []
        promptDeadline = nil
        recentOutput = ""
        answeredHosts = []
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        answerPromptIfPresent(slice)
    }

    private func answerPromptIfPresent(_ slice: ArraySlice<UInt8>) {
        guard !pendingAnswers.isEmpty, let deadline = promptDeadline else { return }
        guard Date() < deadline else { disarmPasswordPrompt(); return }

        recentOutput += String(decoding: slice, as: UTF8.self)
        if recentOutput.count > 300 { recentOutput = String(recentOutput.suffix(300)) }
        let tail = recentOutput.trimmingCharacters(in: .whitespacesAndNewlines)

        // A key passphrase is not the account password.
        guard !tail.lowercased().contains("passphrase") else { return }
        guard tail.contains("assword"), tail.hasSuffix(":") else { return }
        // Asked again for a machine already answered = wrong password. Stop, don't guess.
        if answeredHosts.contains(where: { tail.contains($0) }) { disarmPasswordPrompt(); return }

        // OpenSSH names the machine ("user@host's password:"); match on that. A bare
        // "Password:" is answered only when exactly one password is owed.
        let index: Int
        if let matched = pendingAnswers.firstIndex(where: { !$0.host.isEmpty && tail.contains($0.host) }) {
            index = matched
        } else if answeredHosts.isEmpty && pendingAnswers.count == 1 {
            index = 0
        } else {
            disarmPasswordPrompt()
            return
        }
        let answer = pendingAnswers[index]
        pendingAnswers.removeFirst(index + 1)
        if !answer.host.isEmpty { answeredHosts.append(answer.host) }
        recentOutput = ""
        promptDeadline = pendingAnswers.isEmpty ? nil : Date().addingTimeInterval(15)
        send(txt: answer.password + "\r")
    }

    // MARK: - Event monitors

    private func installMonitors() {
        let rightClick = NSClickGestureRecognizer(target: self, action: #selector(rightClickPaste))
        rightClick.buttonMask = 0x2
        addGestureRecognizer(rightClick)

        // Copy on select + auto-scroll while dragging past the edge.
        addMonitor([.leftMouseUp, .leftMouseDragged]) { [weak self] event in
            guard let self, self.isMine(event) else { return event }
            if event.type == .leftMouseUp {
                self.stopAutoScroll()
                if self.shiftSelecting {
                    self.shiftSelecting = false
                    self.allowMouseReporting = true
                }
                if self.copyOnSelect, self.selectionActive, self.isInside(event),
                   let text = self.getSelection(), !text.isEmpty {
                    Clipboard.copy(text)
                }
            } else {
                self.handleDrag(event)
            }
            return event
        }

        // Shift-click escapes mouse reporting so text can be selected in mc / vim.
        addMonitor([.leftMouseDown]) { [weak self] event in
            guard let self, self.isMine(event), event.modifierFlags.contains(.shift),
                  self.allowMouseReporting, self.isInside(event) else { return event }
            self.shiftSelecting = true
            self.allowMouseReporting = false
            return event
        }

        // Wheel on the alternate screen (no scrollback there) becomes arrow keys.
        addMonitor([.scrollWheel]) { [weak self] event in
            guard let self, self.isMine(event), self.isInside(event) else { return event }
            return self.handleScroll(event) ? nil : event
        }

        // Any key ends the password watch; Option+←/→ move by word when Option is not Meta.
        addMonitor([.keyDown]) { [weak self] event in
            guard let self, self.isMine(event), self.window?.firstResponder === self else { return event }
            self.disarmPasswordPrompt()
            guard !self.optionAsMetaKey,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option else { return event }
            switch event.keyCode {
            case 123: self.send(txt: "\u{1b}b"); return nil
            case 124: self.send(txt: "\u{1b}f"); return nil
            default: return event
            }
        }
    }

    private func addMonitor(_ mask: NSEvent.EventTypeMask, _ handler: @escaping (NSEvent) -> NSEvent?) {
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler) {
            monitors.append(monitor)
        }
    }

    @objc private func rightClickPaste() {
        guard copyOnSelect, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        pasteText(text)
    }

    /// ⌘V: same conversion as right-click.
    override func paste(_ sender: Any) {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty { pasteText(text) }
    }

    /// Newlines become CR (what Enter sends; LF is ^J, which nano reads as Justify), inside
    /// bracketed-paste markers when the remote asked for them.
    private func pasteText(_ raw: String) {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        let bracketed = getTerminal().bracketedPasteMode
        if bracketed { send(data: EscapeSequences.bracketedPasteStart[0...]) }
        send(txt: text)
        if bracketed { send(data: EscapeSequences.bracketedPasteEnd[0...]) }
    }

    private func handleScroll(_ event: NSEvent) -> Bool {
        guard getTerminal().isCurrentBufferAlternate else { return false }
        let lines = wheelLines(event)
        guard lines != 0 else { return true }
        let app = getTerminal().applicationCursor
        let up = app ? "\u{1b}OA" : "\u{1b}[A"
        let down = app ? "\u{1b}OB" : "\u{1b}[B"
        send(txt: String(repeating: lines > 0 ? up : down, count: min(abs(lines), 5)))
        return true
    }

    /// Lines asked for by a wheel event; trackpad deltas are summed until they make a line.
    private func wheelLines(_ event: NSEvent) -> Int {
        guard event.hasPreciseScrollingDeltas else {
            let notches = event.deltaY != 0 ? event.deltaY : event.scrollingDeltaY
            guard notches != 0 else { return 0 }
            return notches > 0 ? max(1, Int(notches.rounded())) : min(-1, Int(notches.rounded()))
        }
        if event.phase == .began { preciseScrollRemainder = 0 }
        preciseScrollRemainder += event.scrollingDeltaY
        let lineHeight = max(1, bounds.height / CGFloat(max(1, getTerminal().rows)))
        let whole = (preciseScrollRemainder / lineHeight).rounded(.towardZero)
        guard whole != 0 else { return 0 }
        preciseScrollRemainder -= whole * lineHeight
        return Int(whole)
    }

    // MARK: - Auto-scroll during drag selection (SwiftTerm computes it but never scrolls)

    private func handleDrag(_ event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        lastDragLocation = event.locationInWindow
        let margin: CGFloat = 6
        if pt.y < margin {
            autoScrollLines = max(1, Int((margin - pt.y) / 10) + 1)
        } else if pt.y > bounds.height - margin {
            autoScrollLines = -max(1, Int((pt.y - bounds.height + margin) / 10) + 1)
        } else {
            stopAutoScroll()
            return
        }
        guard autoScrollTimer == nil else { return }
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickAutoScroll() }
        }
    }

    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        autoScrollLines = 0
    }

    private func tickAutoScroll() {
        let n = autoScrollLines
        guard n != 0 else { return }
        if n > 0 { scrollDown(lines: n) } else { scrollUp(lines: -n) }
        // A synthetic drag at the same spot extends the selection over the new lines.
        guard let win = window, let loc = lastDragLocation,
              let synth = NSEvent.mouseEvent(with: .leftMouseDragged, location: loc, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: win.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        NSApp.postEvent(synth, atStart: false)
    }
}
