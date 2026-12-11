// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — based on mRemoteNXT, Copyright (c) 2026 Razvan Cremenescu
// Modifications Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import AppKit
import Carbon.HIToolbox
import Observation
import MRCore

/// The RDP desktop of one tab. Like TerminalSession, it belongs to the tab and outlives
/// tab switches; the window only holds the view of the tab on screen.
///
/// The connection starts the first time the view is on screen with a real size: the remote
/// desktop is requested at the tab's pixel size, which is only known then. A restored tab
/// that is never looked at never connects.
@MainActor
final class RDPSession {
    let view: ARSRDPView
    /// Files copied in the Windows session, and saving them to the Mac.
    let files = RemoteFileTransfer()

    init(launch: RDPLaunchInfo, onEnded: @escaping () -> Void, onNeedsReconnect: @escaping () -> Void) {
        view = ARSRDPView(launch: launch)
        view.onEnded = onEnded
        view.onNeedsReconnect = onNeedsReconnect
        view.fileTransfer = files
    }

    func terminate() {
        files.cancel()
        view.stop()
    }
    func sendCtrlAltDel() { view.sendCtrlAltDel() }
}

/// Servers too old for the graphics pipeline. Kept in the app's preferences, not in
/// confCons: it is a property of the server, and mRemoteNG would drop an unknown attribute.
enum LegacyGraphicsHosts {
    private static let key = "legacyGraphicsHosts"

    static func contains(_ host: String) -> Bool {
        !host.isEmpty && (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(host.lowercased())
    }

    static func add(_ host: String) {
        guard !host.isEmpty, !contains(host) else { return }
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: key) ?? []) + [host.lowercased()], forKey: key)
    }
}

/// Shows the remote framebuffer (a CGImage in the layer, aspect-fit) and sends input.
final class ARSRDPView: NSView, RDPClientDelegate {
    var onEnded: (() -> Void)?
    var onNeedsReconnect: (() -> Void)?
    weak var fileTransfer: RemoteFileTransfer?

    private let launch: RDPLaunchInfo
    private var client: RDPClient?
    private var didStart = false
    private var desktop = CGSize(width: 1280, height: 800)
    private var resizeWork: DispatchWorkItem?
    private var statusLayer: CATextLayer?
    private var noticeLayer: CALayer?
    private var pendingNotice: String?
    /// Gives up on a server that never answers: FreeRDP waits forever for the reply to its
    /// connection request when the port is forwarded to a machine that is off.
    private var connectWatchdog: DispatchWorkItem?
    private var timedOut = false
    private static let connectTimeout: TimeInterval = 30

    // Modifiers as the server last heard them (Command can stand in for Ctrl, Option can be
    // kept away from Alt, so they are not the Mac's flags one to one).
    private var sentCtrl = false
    private var sentShift = false
    private var sentAlt = false
    /// Keys whose press already went out as a complete keystroke; their release sends nothing.
    private var tappedKeys = Set<UInt16>()

    /// The Windows layout announced at connect time, and the Mac input source it was
    /// announced for. Positions (scancodes) are only safe while that source is still the
    /// one in use — switch to another layout mid-session and typing goes by character.
    private var announcedKLID: UInt32?
    private var announcedSourceID: String?
    private var layoutExact = false

    private var prefs: Preferences { Preferences.shared }

    init(launch: RDPLaunchInfo) {
        self.launch = launch
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .linear
        layer?.minificationFilter = .linear
        showStatus(L("RDP.Connecting", launch.host))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }

    deinit { client?.stop() }

    func stop() {
        connectWatchdog?.cancel()
        connectWatchdog = nil
        client?.stop()
        client = nil
    }

    // MARK: - Starting and sizing

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        startIfNeeded()
        updateTrackingAreas()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        startIfNeeded()
    }

    override func layout() {
        super.layout()
        if didStart { scheduleResize() } else { startIfNeeded() }
        layoutNotice()
        if let s = statusLayer { layoutStatus(s) }
    }

    private enum Sizing {
        case fit(follows: Bool)
        case fixed(w: Int, h: Int)
        case smart
    }

    private lazy var sizing: Sizing = {
        let r = launch.resolution
        switch r {
        case "SmartSize":
            return .smart
        case "Fullscreen":
            let screen = window?.screen ?? NSScreen.main
            let s = screen?.backingScaleFactor ?? 2
            let f = screen?.frame.size ?? CGSize(width: 1920, height: 1080)
            return .fixed(w: Int(f.width * s), h: Int(f.height * s))
        default:
            if r.hasPrefix("Res"), let x = r.firstIndex(of: "x"),
               let w = Int(r[r.index(r.startIndex, offsetBy: 3)..<x]), let h = Int(r[r.index(after: x)...]) {
                return .fixed(w: w, h: h)
            }
            return .fit(follows: launch.automaticResize)
        }
    }()

    /// Desktop size in pixels: the tab's size (Retina pixels unless turned off) or a fixed one.
    private func targetPixels() -> (w: Int, h: Int, scalePct: Int) {
        if case .fixed(let fw, let fh) = sizing {
            return (max(640, min(8192, fw - fw % 2)), max(480, min(8192, fh - fh % 2)), 100)
        }
        let scale = prefs.rdpRetina ? (window?.backingScaleFactor ?? 2) : 1
        var w = Int((bounds.width * scale).rounded()), h = Int((bounds.height * scale).rounded())
        w -= w % 2; h -= h % 2
        return (max(640, min(3840, w)), max(480, min(2160, h)), Int(scale * 100))
    }

    private func startIfNeeded() {
        guard !didStart, window != nil, bounds.width > 100, bounds.height > 100 else { return }
        didStart = true
        let t = targetPixels()
        desktop = CGSize(width: t.w, height: t.h)

        let (user, domain) = Self.splitDomain(launch.user, launch.domain)
        let c = RDPClient(host: launch.host, port: Int32(launch.port), username: user, domain: domain,
                          password: launch.password, width: Int32(t.w), height: Int32(t.h),
                          scale: Int32(t.scalePct), sharedFolder: launch.sharedFolder,
                          useLegacyGraphics: LegacyGraphicsHosts.contains(launch.host))
        c.delegate = self
        applyGateway(to: c, user: user, domain: domain)

        // The layout travels in the client info PDU, so it must be set before connecting.
        let layout = KeyboardLayoutID.current()
        if let klid = layout.klid {
            c.setKeyboardLayout(klid)
            announcedKLID = klid
            announcedSourceID = layout.sourceID
            layoutExact = layout.match == .exact
        }
        if layout.match != .exact {
            pendingNotice = layout.match == .closest
                ? L("RDP.KeyboardClosest", layout.name) : L("RDP.KeyboardUnknown", layout.name)
        }
        client = c
        c.start()
        armWatchdog()
    }

    private func armWatchdog() {
        connectWatchdog?.cancel()
        timedOut = false
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.timedOut = true
            self.client?.stop()
            self.client = nil
            self.showStatus(L("RDP.Reason.Timeout", self.launch.host, Int(Self.connectTimeout)))
            self.onEnded?()
        }
        connectWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectTimeout, execute: work)
    }

    /// "DOMAIN\user" in the user field, when the domain field is empty.
    private static func splitDomain(_ user: String, _ domain: String) -> (String, String) {
        guard domain.isEmpty, let r = user.range(of: "\\") else { return (user, domain) }
        return (String(user[r.upperBound...]), String(user[..<r.lowerBound]))
    }

    private func applyGateway(to c: RDPClient, user: String, domain: String) {
        guard let gw = launch.gateway else { return }
        let (host, port) = RDPFile.splitHostPort(gw.host, defaultPort: 443)
        let (gwUser, gwDomain) = gw.sameCredentials ? (user, domain) : Self.splitDomain(gw.user, gw.domain)
        c.setGatewayHost(host, port: Int32(port), usage: gw.detect ? 2 : 1,
                         sameCredentials: gw.sameCredentials, username: gwUser, domain: gwDomain,
                         password: gw.sameCredentials ? launch.password : gw.password)
    }

    /// Only a desktop that follows the window is resized (debounced); others are scaled.
    private func scheduleResize() {
        guard case .fit(follows: true) = sizing, window != nil, bounds.width > 100, bounds.height > 100 else { return }
        let t = targetPixels()
        guard t.w != Int(desktop.width) || t.h != Int(desktop.height) else { return }
        resizeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.desktop = CGSize(width: t.w, height: t.h)
            self.client?.resize(toWidth: Int32(t.w), height: Int32(t.h), scale: Int32(t.scalePct))
        }
        resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func sendCtrlAltDel() {
        let keys = [RDPSpecialKey.keyControl, .keyAlt, .keyDelete].map(\.rawValue)
        keys.forEach { client?.keySpecial($0, down: true) }
        keys.reversed().forEach { client?.keySpecial($0, down: false) }
    }

    // MARK: - Overlays

    private func showStatus(_ text: String) {
        let tl = statusLayer ?? CATextLayer()
        tl.string = text
        tl.fontSize = 14
        tl.foregroundColor = NSColor.white.cgColor
        tl.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        tl.alignmentMode = .center
        tl.isWrapped = true
        tl.contentsScale = window?.backingScaleFactor ?? 2
        tl.zPosition = 100
        if statusLayer == nil { layer?.addSublayer(tl); statusLayer = tl }
        layoutStatus(tl)
    }

    private func layoutStatus(_ tl: CATextLayer) {
        let text = (tl.string as? String) ?? ""
        let lines = max(1, text.components(separatedBy: "\n").count) + (text.count > 90 ? 1 : 0)
        let h = CGFloat(lines) * 19 + 12
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tl.frame = CGRect(x: 0, y: bounds.midY - h / 2, width: max(1, bounds.width), height: h)
        CATransaction.commit()
    }

    private func clearStatus() {
        statusLayer?.removeFromSuperlayer()
        statusLayer = nil
    }

    /// A strip over the top of the desktop that fades after a few seconds.
    private func showNotice(_ text: String) {
        noticeLayer?.removeFromSuperlayer()
        let strip = CALayer()
        strip.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        strip.zPosition = 101
        let label = CATextLayer()
        label.string = text
        label.fontSize = 13
        label.foregroundColor = NSColor.white.cgColor
        label.alignmentMode = .center
        label.isWrapped = true
        label.contentsScale = window?.backingScaleFactor ?? 2
        strip.addSublayer(label)
        layer?.addSublayer(strip)
        noticeLayer = strip
        layoutNotice()
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self, weak strip] in
            guard let self, let strip, self.noticeLayer === strip else { return }
            strip.removeFromSuperlayer()
            self.noticeLayer = nil
        }
    }

    private func layoutNotice() {
        guard let strip = noticeLayer, let label = strip.sublayers?.first else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.frame = CGRect(x: 0, y: bounds.height - 46, width: max(1, bounds.width), height: 46)
        label.frame = strip.bounds.insetBy(dx: 16, dy: 6)
        CATransaction.commit()
    }

    // MARK: - RDPClientDelegate

    func rdpClient(_ client: RDPClient, didConnectWithWidth width: Int32, height: Int32) {
        connectWatchdog?.cancel()
        connectWatchdog = nil
        desktop = CGSize(width: Int(width), height: Int(height))
    }

    func rdpClient(_ client: RDPClient, didUpdate image: CGImage) {
        if statusLayer != nil { clearStatus() }
        layer?.contents = image
        if let notice = pendingNotice {
            pendingNotice = nil
            showNotice(notice)
        }
    }

    func rdpClient(_ client: RDPClient, didUpdateCursor image: CGImage, hotSpot: CGPoint) {
        // Remote pixels are backing pixels here; divide or every cursor is drawn twice as big.
        let scale = window?.backingScaleFactor ?? 2
        let size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        guard size.width > 0, size.height > 0 else { return }
        applyCursor(NSCursor(image: NSImage(cgImage: image, size: size),
                             hotSpot: NSPoint(x: hotSpot.x / scale, y: hotSpot.y / scale)))
    }

    func rdpClientDidHideCursor(_ client: RDPClient) {
        // A transparent cursor, not NSCursor.hide(): that is a global counter.
        applyCursor(NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero))
    }

    func rdpClientDidResetCursor(_ client: RDPClient) { applyCursor(nil) }

    func rdpClient(_ client: RDPClient, didCopy files: [RDPRemoteFile]) {
        fileTransfer?.receive(files, from: client)
    }

    func rdpClientRemoteClipboardDidChange(_ client: RDPClient) {
        fileTransfer?.remoteClipboardChanged()
    }

    func rdpClient(_ client: RDPClient, gatewayMessage message: String,
                   consentRequired: Bool, reply: @escaping (Bool) -> Void) {
        // The server answered; the user may take their time reading this.
        connectWatchdog?.cancel()
        let alert = NSAlert()
        alert.messageText = L("RDP.GatewayMessage", launch.name)
        alert.informativeText = message
        if consentRequired {
            alert.addButton(withTitle: L("RDP.GatewayAccept"))
            alert.addButton(withTitle: L("RDP.GatewayDecline"))
        } else {
            alert.addButton(withTitle: "OK")
        }
        guard let window else { reply(alert.runModal() == .alertFirstButtonReturn); return }
        alert.beginSheetModal(for: window) { reply($0 == .alertFirstButtonReturn) }
    }

    func rdpClientNeedsLegacyGraphics(_ client: RDPClient) {
        guard !LegacyGraphicsHosts.contains(launch.host) else { return }
        LegacyGraphicsHosts.add(launch.host)
        showStatus(L("RDP.ReconnectingLegacy"))
        onNeedsReconnect?()
    }

    func rdpClient(_ client: RDPClient, isReconnectingAttempt attempt: Int32) {
        showStatus(attempt == 0 ? L("RDP.Reconnecting", launch.host)
                                : L("RDP.ReconnectingAttempt", launch.host, Int(attempt)))
    }

    func rdpClient(_ client: RDPClient, didDisconnectWithError error: String?, reason: String?) {
        connectWatchdog?.cancel()
        connectWatchdog = nil
        // The watchdog already said why and ended the tab.
        if timedOut { return }
        // `reason` is a key such as "RDP.Reason.AuthFailed"; FreeRDP's own wording goes under it.
        if let reason {
            let text = NSLocalizedString(reason, comment: "")
            showStatus((text == reason ? L("RDP.Disconnected") : text) + (error.map { "\n" + $0 } ?? ""))
        } else {
            showStatus(error ?? L("RDP.Disconnected"))
        }
        onEnded?()
    }

    // MARK: - Remote pointer

    private var remoteCursor: NSCursor?

    private func applyCursor(_ cursor: NSCursor?) {
        remoteCursor = cursor
        applyCursorIfInside()
    }

    override func resetCursorRects() {
        if let c = remoteCursor { addCursorRect(bounds, cursor: c) } else { super.resetCursorRects() }
    }

    override func cursorUpdate(with event: NSEvent) {
        if let c = remoteCursor { c.set() } else { super.cursorUpdate(with: event) }
    }

    override func mouseEntered(with event: NSEvent) { applyCursorIfInside() }

    override func mouseExited(with event: NSEvent) {
        if let mine = remoteCursor, NSCursor.current === mine { NSCursor.arrow.set() }
    }

    /// AppKit only asks for the cursor when the pointer crosses into the view; a session that
    /// connects under a motionless pointer would keep the arrow until the mouse moved.
    private func applyCursorIfInside() {
        guard let w = window, w.isKeyWindow,
              bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        let wanted = remoteCursor ?? .arrow
        if NSCursor.current !== wanted { wanted.set() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard window != nil else { return }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.activeInKeyWindow, .mouseMoved, .cursorUpdate,
                                                 .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self, userInfo: nil))
        applyCursorIfInside()
    }

    // MARK: - Mouse

    /// View point → remote desktop pixel, through the aspect-fit letterboxing.
    private func rdpPoint(_ event: NSEvent) -> (Int32, Int32) {
        let p = convert(event.locationInWindow, from: nil)
        let vw = bounds.width, vh = bounds.height
        guard vw > 0, vh > 0, desktop.width > 0, desktop.height > 0 else { return (0, 0) }
        let imgAspect = desktop.width / desktop.height
        var drawW = vw, drawH = vh, offX: CGFloat = 0, offY: CGFloat = 0
        if vw / vh > imgAspect { drawW = vh * imgAspect; offX = (vw - drawW) / 2 }
        else { drawH = vw / imgAspect; offY = (vh - drawH) / 2 }
        let x = Int32((((p.x - offX) / drawW) * desktop.width).rounded())
        let y = Int32(((1 - (p.y - offY) / drawH) * desktop.height).rounded())   // RDP is top-left
        return (max(0, min(Int32(desktop.width) - 1, x)), max(0, min(Int32(desktop.height) - 1, y)))
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func move(_ e: NSEvent) { let (x, y) = rdpPoint(e); client?.mouseMoveTo(x: x, y: y) }
    private func button(_ b: Int32, _ down: Bool, _ e: NSEvent) {
        let (x, y) = rdpPoint(e); client?.mouseButton(b, down: down, x: x, y: y)
    }

    override func mouseMoved(with e: NSEvent) { move(e) }
    override func mouseDragged(with e: NSEvent) { move(e) }
    override func rightMouseDragged(with e: NSEvent) { move(e) }
    override func otherMouseDragged(with e: NSEvent) { move(e) }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        button(1, true, e)
    }
    override func mouseUp(with e: NSEvent) { button(1, false, e) }
    override func rightMouseDown(with e: NSEvent) { button(2, true, e) }
    override func rightMouseUp(with e: NSEvent) { button(2, false, e) }
    override func otherMouseDown(with e: NSEvent) { button(3, true, e) }
    override func otherMouseUp(with e: NSEvent) { button(3, false, e) }

    /// Trackpad deltas are summed until they make a notch, so slow scrolling still scrolls.
    private var scrollRemainder: CGFloat = 0
    override func scrollWheel(with e: NSEvent) {
        let (x, y) = rdpPoint(e)
        var steps: Int32
        if e.hasPreciseScrollingDeltas {
            if e.phase == .began { scrollRemainder = 0 }
            scrollRemainder += e.scrollingDeltaY
            let whole = (scrollRemainder / 10).rounded(.towardZero)
            guard whole != 0 else { return }
            scrollRemainder -= whole * 10
            steps = Int32(whole)
        } else {
            steps = Int32(e.deltaY.rounded())
            if steps == 0 { steps = e.deltaY > 0 ? 1 : (e.deltaY < 0 ? -1 : 0) }
        }
        if steps != 0 { client?.scrollSteps(steps, x: x, y: y) }
    }

    // MARK: - Keyboard

    /// Whether the Command key held in `flags` is one that stands in for Ctrl. The
    /// device-dependent bits tell left (0x08) and right (0x10) Command apart.
    private func commandIsCtrl(_ flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.contains(.command) else { return false }
        switch prefs.rdpCommandAsCtrl {
        case "left": return flags.rawValue & 0x08 != 0
        case "right": return flags.rawValue & 0x10 != 0
        case "none": return false
        default: return true
        }
    }

    /// Key equivalents reach the view before the menu bar. With Command acting as Ctrl, the
    /// session takes them (⌘C ⌘V ⌘Z ⌘N ⌘R … become Ctrl shortcuts in Windows), except the
    /// few that must stay with the Mac: quit, close tab, hide, minimize, settings, switch
    /// window, ⌘⇧[ / ⌘⇧] to change tabs, ⌘⇧F full screen, ⌘⇧D separate window, ⌃⌘F.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.type == .keyDown, window?.firstResponder === self, commandIsCtrl(e.modifierFlags)
        else { return super.performKeyEquivalent(with: e) }
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if mods == .command, ["q", "w", "h", "m", "`", ","].contains(ch) {
            return super.performKeyEquivalent(with: e)
        }
        if mods == [.command, .shift], ["[", "]", "{", "}", "f", "d"].contains(ch) {
            return super.performKeyEquivalent(with: e)
        }
        if mods == [.command, .control], ch == "f" {   // the system's full-screen shortcut
            return super.performKeyEquivalent(with: e)
        }
        handleKey(e, down: true)   // the release arrives as a normal keyUp
        return true
    }

    override func keyDown(with e: NSEvent) { handleKey(e, down: true) }
    override func keyUp(with e: NSEvent) { handleKey(e, down: false) }

    /// Modifier changes → Shift / Ctrl / Alt on the server. Command becomes Ctrl, so Mac
    /// shortcuts (⌘C, ⌘V, ⌘Z) work as Windows ones.
    override func flagsChanged(with event: NSEvent) {
        let flags = event.modifierFlags
        let ctrl = flags.contains(.control) || commandIsCtrl(flags)
        if ctrl != sentCtrl { client?.keySpecial(RDPSpecialKey.keyControl.rawValue, down: ctrl); sentCtrl = ctrl }
        let shift = flags.contains(.shift)
        if shift != sentShift { client?.keySpecial(RDPSpecialKey.keyShift.rawValue, down: shift); sentShift = shift }
        let alt = flags.contains(.option) && prefs.rdpOptionAsAlt
        if alt != sentAlt { client?.keySpecial(RDPSpecialKey.keyAlt.rawValue, down: alt); sentAlt = alt }
    }

    /// The layout announced at connect time is still the Mac's current input source.
    private var positionsAreSafe: Bool {
        announcedKLID != nil && layoutExact && KeyboardLayoutID.currentSourceID == announcedSourceID
    }

    private func handleKey(_ e: NSEvent, down: Bool) {
        let flags = e.modifierFlags
        let redirected = commandIsCtrl(flags)
        // A Command key that isn't Ctrl belongs to the Mac (menus); don't type the letter.
        if flags.contains(.command), !redirected { return }
        let ctrlHeld = flags.contains(.control) || redirected

        // Ctrl+Option+Delete = Ctrl+Alt+Del (the Mac's Delete is the PC's Backspace).
        if e.keyCode == 51, ctrlHeld, flags.contains(.option) {
            if down {
                let alt = RDPSpecialKey.keyAlt.rawValue, del = RDPSpecialKey.keyDelete.rawValue
                if !sentAlt { client?.keySpecial(alt, down: true) }
                client?.keySpecial(del, down: true)
                client?.keySpecial(del, down: false)
                if !sentAlt { client?.keySpecial(alt, down: false) }
            }
            return
        }
        if let special = Self.specialKey(for: e.keyCode) {
            client?.keySpecial(special, down: down)
            return
        }
        if let scan = Self.extendedKey(for: e.keyCode) {
            client?.keyScancode(scan.code, extended: scan.extended, down: down)
            return
        }
        // Shortcuts must go as scancodes: Windows reads a character event as literal text
        // and ignores held modifiers, so Ctrl+"c" would just type c.
        if ctrlHeld, let code = Self.scancode(for: e.keyCode) {
            client?.keyScancode(code, extended: false, down: down)
            return
        }
        let optionComposes = flags.contains(.option) && e.characters != e.charactersIgnoringModifiers
        if !down, tappedKeys.remove(e.keyCode) != nil { return }
        // What Option composes, or anything while the layouts only come close: send the key
        // that types it on the Windows layout, so console programs get a real keystroke.
        if down, announcedSourceID == KeyboardLayoutID.currentSourceID,
           optionComposes || !layoutExact, typeOnWindowsLayout(e) {
            tappedKeys.insert(e.keyCode)
            return
        }
        // Plain typing by key position (powershell and other raw-input consoles ignore
        // events without a virtual key code) — only while the announced layout is in use.
        if positionsAreSafe, !optionComposes, let code = Self.scancode(for: e.keyCode) {
            client?.keyScancode(code, extended: false, down: down)
            return
        }
        // Otherwise the character itself. Empty = a dead key waiting for the next press.
        guard let scalar = e.characters?.unicodeScalars.first else { return }
        // Option already pressed Alt on the server; release it or "@" arrives as Alt+@.
        if down, sentAlt, optionComposes {
            client?.keySpecial(RDPSpecialKey.keyAlt.rawValue, down: false)
            sentAlt = false
        }
        client?.keyChar(UInt16(scalar.value & 0xFFFF), down: down)
    }

    /// Types the event's character as the key producing it on the announced Windows layout.
    private func typeOnWindowsLayout(_ e: NSEvent) -> Bool {
        guard let klid = announcedKLID, let client, let chars = e.characters, chars.count == 1,
              let ch = chars.first, let key = WindowsLayouts.key(for: ch, klid: klid) else { return false }
        let shift = RDPSpecialKey.keyShift.rawValue
        if sentAlt {
            client.keySpecial(RDPSpecialKey.keyAlt.rawValue, down: false)
            sentAlt = false
        }
        let flipShift = key.shift != sentShift
        if flipShift { client.keySpecial(shift, down: key.shift) }
        if key.altGr { client.keyScancode(0x38, extended: true, down: true) }
        client.keyScancode(key.scancode, extended: false, down: true)
        client.keyScancode(key.scancode, extended: false, down: false)
        if key.altGr { client.keyScancode(0x38, extended: true, down: false) }
        if flipShift { client.keySpecial(shift, down: sentShift) }
        return true
    }

    /// macOS virtual keycode → PC set-1 scancode for the main block, by physical position.
    static func scancode(for keyCode: UInt16) -> UInt8? {
        // On ISO keyboards macOS reports the key left of Z as kVK_ANSI_Grave (50): that is
        // the PC's 102nd key there, and the key left of 1 arrives as kVK_ISO_Section (10).
        if keyCode == 50 { return KeyboardLayoutID.keyboardIsISO ? 0x56 : 0x29 }
        return scanTable[keyCode]
    }

    private static let scanTable: [UInt16: UInt8] = [
            0: 0x1E, 11: 0x30, 8: 0x2E, 2: 0x20, 14: 0x12, 3: 0x21, 5: 0x22, 4: 0x23, 34: 0x17,
            38: 0x24, 40: 0x25, 37: 0x26, 46: 0x32, 45: 0x31, 31: 0x18, 35: 0x19, 12: 0x10,
            15: 0x13, 1: 0x1F, 17: 0x14, 32: 0x16, 9: 0x2F, 13: 0x11, 7: 0x2D, 16: 0x15, 6: 0x2C,
            29: 0x0B, 18: 0x02, 19: 0x03, 20: 0x04, 21: 0x05, 23: 0x06, 22: 0x07, 26: 0x08,
            28: 0x09, 25: 0x0A,
            27: 0x0C, 24: 0x0D, 33: 0x1A, 30: 0x1B, 42: 0x2B, 41: 0x27, 39: 0x28,
            10: 0x29, 43: 0x33, 47: 0x34, 44: 0x35,
    ]

    static func specialKey(for keyCode: UInt16) -> Int? {
        switch keyCode {
        case 36, 76: return RDPSpecialKey.keyEnter.rawValue
        case 51: return RDPSpecialKey.keyBackspace.rawValue
        case 117: return RDPSpecialKey.keyDelete.rawValue
        case 48: return RDPSpecialKey.keyTab.rawValue
        case 53: return RDPSpecialKey.keyEscape.rawValue
        case 49: return RDPSpecialKey.keySpace.rawValue
        case 126: return RDPSpecialKey.keyUp.rawValue
        case 125: return RDPSpecialKey.keyDown.rawValue
        case 123: return RDPSpecialKey.keyLeft.rawValue
        case 124: return RDPSpecialKey.keyRight.rawValue
        default: return nil
        }
    }

    /// F-keys and the navigation block, which have no character to send.
    static func extendedKey(for keyCode: UInt16) -> (code: UInt8, extended: Bool)? {
        switch keyCode {
        case 122: return (0x3B, false)  // F1
        case 120: return (0x3C, false)  // F2
        case 99: return (0x3D, false)   // F3
        case 118: return (0x3E, false)  // F4
        case 96: return (0x3F, false)   // F5
        case 97: return (0x40, false)   // F6
        case 98: return (0x41, false)   // F7
        case 100: return (0x42, false)  // F8
        case 101: return (0x43, false)  // F9
        case 109: return (0x44, false)  // F10
        case 103: return (0x57, false)  // F11
        case 111: return (0x58, false)  // F12
        case 115: return (0x47, true)   // Home
        case 119: return (0x4F, true)   // End
        case 116: return (0x49, true)   // Page Up
        case 121: return (0x51, true)   // Page Down
        case 114: return (0x52, true)   // Help/Insert
        default: return nil
        }
    }
}

// MARK: - Keyboard layout

/// The macOS input source translated to the Windows keyboard layout id (KLID) the server
/// needs to read key positions. `.exact`: both base and Shift levels agree key for key;
/// `.closest`: letters and digits agree, some punctuation does not. Layouts whose letters
/// would come out wrong are left out on purpose — typing then goes by character.
@MainActor
enum KeyboardLayoutID {
    enum Match { case exact, closest }

    struct Resolution {
        let name: String
        let sourceID: String
        let klid: UInt32?
        let match: Match?
    }

    private static let map: [String: (UInt32, Match)] = [
        "US": (0x0000_0409, .exact), "ABC": (0x0000_0409, .exact), "USExtended": (0x0000_0409, .exact),
        "Australian": (0x0000_0409, .exact), "Canadian": (0x0000_0409, .exact), "Dutch": (0x0000_0409, .exact),
        "Brazilian": (0x0000_0409, .exact), "ABC-India": (0x0000_0409, .closest),
        "USInternational-PC": (0x0002_0409, .exact), "Brazilian-Pro": (0x0002_0409, .exact),
        "Dvorak": (0x0001_0409, .exact), "DVORAK-QWERTYCMD": (0x0001_0409, .exact),
        "Dvorak-Left": (0x0003_0409, .exact), "Dvorak-Right": (0x0004_0409, .exact),
        "Maori": (0x0000_0481, .exact), "NewZealand": (0x0000_0481, .closest), "Maltese": (0x0000_043A, .closest),
        "British-PC": (0x0000_0809, .exact), "British": (0x0000_0809, .closest), "Irish": (0x0000_1809, .closest),
        "IrishExtended": (0x0000_1809, .closest), "Welsh": (0x0000_0452, .closest),
        "Canadian-CSA": (0x0001_1009, .exact), "CanadianFrench-PC": (0x0000_1009, .closest),
        "German": (0x0000_0407, .exact), "German-DIN-2137": (0x0000_0407, .exact), "ABC-QWERTZ": (0x0000_0407, .exact),
        "Austrian": (0x0000_0407, .exact), "SwissGerman": (0x0000_0807, .exact), "SwissFrench": (0x0000_100C, .exact),
        "French": (0x0000_080C, .exact), "French-numerical": (0x0000_080C, .exact), "ABC-AZERTY": (0x0000_080C, .exact),
        "Belgian": (0x0000_080C, .exact), "French-PC": (0x0000_040C, .exact),
        "Italian-Pro": (0x0000_0410, .exact), "Spanish-ISO": (0x0000_040A, .exact), "Spanish": (0x0000_040A, .closest),
        "LatinAmerican": (0x0000_080A, .exact), "Portuguese": (0x0000_0816, .closest),
        "Brazilian-ABNT2": (0x0001_0416, .exact),
        "Swedish": (0x0000_041D, .exact), "Swedish-Pro": (0x0000_041D, .exact), "SwedishSami-PC": (0x0000_041D, .exact),
        "Finnish": (0x0000_040B, .exact), "FinnishExtended": (0x0002_083B, .exact), "FinnishSami-PC": (0x0001_083B, .exact),
        "Danish": (0x0000_0406, .exact), "Norwegian": (0x0000_0414, .closest), "NorwegianExtended": (0x0000_0414, .closest),
        "NorwegianSami-PC": (0x0000_0414, .closest), "Icelandic": (0x0000_040F, .exact), "Faroese": (0x0000_0438, .exact),
        "PolishPro": (0x0000_0415, .exact), "Polish": (0x0001_0415, .closest), "Czech": (0x0000_0405, .exact),
        "Czech-QWERTY": (0x0001_0405, .exact), "Slovak": (0x0000_041B, .exact), "Slovak-QWERTY": (0x0001_041B, .exact),
        "Hungarian": (0x0000_040E, .exact), "Croatian-PC": (0x0000_041A, .exact),
        "Romanian-Standard": (0x0001_0418, .exact), "Romanian": (0x0001_0418, .closest), "Albanian": (0x0000_041C, .closest),
        "Estonian": (0x0000_0425, .exact), "Lithuanian": (0x0001_0427, .exact), "Lithuanian-LST1582": (0x0002_0427, .closest),
        "Latvian": (0x0001_0426, .closest),
        "Turkish-Standard": (0x0001_041F, .exact), "Turkish": (0x0001_041F, .closest),
        "Turkish-QWERTY-PC": (0x0000_041F, .exact), "Turkish-QWERTY": (0x0000_041F, .closest), "Azeri": (0x0000_042C, .exact),
        "RussianWin": (0x0000_0419, .exact), "Russian": (0x0000_0419, .closest), "Russian-Phonetic": (0x0002_0419, .exact),
        "Ukrainian-PC": (0x0000_0422, .exact), "Ukrainian": (0x0000_0422, .closest), "Byelorussian": (0x0000_0423, .exact),
        "Bulgarian": (0x0000_0402, .exact), "Bulgarian-Phonetic": (0x0004_0402, .exact), "Serbian": (0x0000_0C1A, .exact),
        "Macedonian": (0x0000_042F, .closest), "Kazakh": (0x0000_043F, .closest),
        "Greek": (0x0000_0408, .exact), "GreekPolytonic": (0x0006_0408, .closest), "Hebrew-PC": (0x0000_040D, .exact),
        "Hebrew": (0x0000_040D, .closest), "ArabicPC": (0x0000_0401, .closest), "Arabic": (0x0000_0401, .closest),
        "Persian-ISIRI2901": (0x0005_0429, .exact), "Persian": (0x0005_0429, .closest),
        "Georgian-QWERTY": (0x0001_0437, .exact), "Thai": (0x0000_041E, .exact), "Thai-PattaChote": (0x0001_041E, .exact),
        "Vietnamese": (0x0000_042A, .exact),
    ]

    /// The current input source id, kept up to date by a notification instead of asking
    /// the Text Input Sources API on every keystroke.
    private(set) static var currentSourceID: String = readSourceID()
    private static var observer: NSObjectProtocol?

    /// Call once at launch.
    static func startWatching() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { currentSourceID = readSourceID() }
            }
    }

    private static func readSourceID() -> String {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    static func current() -> Resolution {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
        else { return Resolution(name: "?", sourceID: "", klid: nil, match: nil) }
        let id = Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String
        currentSourceID = id
        var name = id
        if let rawName = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) {
            name = Unmanaged<CFString>.fromOpaque(rawName).takeUnretainedValue() as String
        }
        let prefix = "com.apple.keylayout."
        guard id.hasPrefix(prefix), let hit = map[String(id.dropFirst(prefix.count))] else {
            return Resolution(name: name, sourceID: id, klid: nil, match: nil)
        }
        return Resolution(name: name, sourceID: id, klid: hit.0, match: hit.1)
    }

    /// Whether the keyboard last typed on is ISO-shaped (extra key left of Z).
    static var keyboardIsISO: Bool {
        KBGetLayoutType(Int16(LMGetKbdType())) == UInt32(kKeyboardISO)
    }
}

// MARK: - Files copied in the Windows session

/// Files copied in Windows (Ctrl+C in Explorer) reach the Mac as a list of names and sizes;
/// their contents travel over the clipboard channel only when the user saves them, a chunk
/// at a time. The list is locked on the server when it is announced, so it stays readable
/// after the Windows clipboard moves on.
@MainActor
@Observable
final class RemoteFileTransfer {
    struct Offer {
        let files: [RDPRemoteFile]
        /// Regular files (folders are not counted).
        let fileCount: Int
        /// Bytes of all files; nil when the server left some sizes out.
        let totalBytes: Int64?
        let lock: UInt32
    }

    enum Phase: Equatable {
        case idle
        case running(done: Int64, total: Int64?, file: String, index: Int, count: Int)
        case finished(folder: URL, items: [URL], count: Int)
        case failed(String)
        case cancelled
    }

    enum Mode { case save, clipboard }

    private(set) var offer: Offer?
    private(set) var phase: Phase = .idle
    /// What the running (or last) copy is for: a folder the user chose, or the Mac clipboard.
    private(set) var mode: Mode = .save
    /// The bar is hidden (closed by the user, or the offer went stale).
    var hidden = true

    var isRunning: Bool { if case .running = phase { return true }; return false }

    @ObservationIgnored private weak var client: RDPClient?
    @ObservationIgnored private var flag = CancelFlag()
    /// A list that came while a copy was running: offered when it ends.
    @ObservationIgnored private var queued: (files: [RDPRemoteFile], client: RDPClient)?
    @ObservationIgnored private var hideWork: DispatchWorkItem?
    @ObservationIgnored private var lastFolder: URL?

    nonisolated private static let chunk: UInt32 = 1 << 20

    // MARK: Offers

    func receive(_ files: [RDPRemoteFile], from client: RDPClient) {
        guard !files.isEmpty else { return }
        if isRunning {
            queued = (files, client)
            // The Mac clipboard follows the newest Windows copy; a save the user asked for
            // runs to its end.
            if mode == .clipboard { flag.set() }
            return
        }
        adopt(files, from: client)
        copyToMacClipboardIfSmall()
    }

    /// Small copies go straight to the Mac clipboard, the limit being a setting: then ⌘V in
    /// Finder simply works. Bigger ones wait for a button, so copying a folder of films
    /// between two Windows folders does not pull it across the network for nothing.
    private func copyToMacClipboardIfSmall() {
        let limitMB = Preferences.shared.rdpClipboardFilesLimitMB
        guard limitMB > 0, let offer, let total = offer.totalBytes, total <= Int64(limitMB) << 20 else { return }
        copyToMacClipboard()
    }

    /// The copied files go on the Mac clipboard at once, promised; they are fetched into a
    /// cache folder now, and a paste that comes before they arrive waits for them.
    func copyToMacClipboard() {
        guard let offer, let client, !isRunning else { return }
        let folder = RemoteClipboard.shared.newCacheFolder()
        let plan = Self.plan(offer.files, into: folder)
        guard !plan.topLevel.isEmpty else { return }
        RemoteClipboard.shared.publish(plan.topLevel, folder: folder, client: client)
        start(plan, folder: folder, mode: .clipboard)
    }

    /// Windows copied something else: an offer from an older copy is out of date for the
    /// eye, though its lock keeps it readable. A new file list, if any, follows this call.
    func remoteClipboardChanged() {
        guard !isRunning else { return }
        if case .finished = phase { return }   // let the "saved" message finish its time
        hidden = true
    }

    private func adopt(_ files: [RDPRemoteFile], from client: RDPClient) {
        let newLock = files.first?.clipDataId ?? 0
        if let old = offer, old.lock != 0, old.lock != newLock { self.client?.unlockRemoteClipboard(old.lock) }
        self.client = client
        let regular = files.filter { !$0.isDirectory }
        let sizes = regular.map(\.size)
        offer = Offer(files: files, fileCount: regular.count,
                      totalBytes: sizes.contains { $0 < 0 } ? nil : sizes.reduce(0, +),
                      lock: newLock)
        hideWork?.cancel()
        phase = .idle
        hidden = false
    }

    func dismiss() {
        hideWork?.cancel()
        hidden = true
        if !isRunning { phase = .idle }
    }

    // MARK: Saving

    static var downloadsFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    func chooseFolderAndSave(window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Files.SaveHere")
        panel.directoryURL = Self.downloadsFolder
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.save(to: url)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) }
        else { handler(panel.runModal()) }
    }

    /// Again, into the folder of the last attempt.
    func retry() {
        save(to: lastFolder ?? Self.downloadsFolder)
    }

    func save(to folder: URL) {
        guard let offer, !isRunning else { return }
        lastFolder = folder
        let plan = Self.plan(offer.files, into: folder)
        guard !plan.files.isEmpty || !plan.directories.isEmpty else {
            phase = .failed(L("Files.NothingToSave"))
            return
        }
        start(plan, folder: folder, mode: .save)
    }

    private func start(_ plan: Plan, folder: URL, mode: Mode) {
        guard let offer, let client else { return }
        self.mode = mode
        let flag = CancelFlag()
        self.flag = flag
        hideWork?.cancel()
        hidden = false
        phase = .running(done: 0, total: offer.totalBytes, file: "", index: 0, count: plan.files.count)
        client.beginRemoteFileTransfer()
        let total = offer.totalBytes
        // RDPClient guards its own state; it is used from this one copy thread meanwhile.
        nonisolated(unsafe) let rdp = client
        // Not above the RDP thread it waits on: a higher class waiting on it is a priority inversion.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let outcome = Self.run(plan, total: total, client: rdp, flag: flag) { progress in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.progress(progress, flag: flag) } }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    rdp.endRemoteFileTransfer()
                    self?.finish(outcome, plan: plan, folder: folder)
                }
            }
        }
    }

    func cancel() {
        flag.set()
    }

    private func progress(_ p: Phase, flag: CancelFlag) {
        guard flag === self.flag, isRunning, !flag.isSet else { return }
        phase = p
    }

    private func finish(_ outcome: Outcome, plan: Plan, folder: URL) {
        if mode == .clipboard {
            if case .done = outcome { RemoteClipboard.shared.markReady(folder) }
            else { RemoteClipboard.shared.markFailed(folder) }
        }
        switch outcome {
        case .done:
            phase = .finished(folder: folder, items: plan.topLevel, count: plan.files.count)
            let work = DispatchWorkItem { [weak self] in
                guard let self, case .finished = self.phase else { return }
                self.hidden = true
                self.phase = .idle
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (mode == .clipboard ? 6 : 15), execute: work)
        case .cancelled:
            phase = .cancelled
        case .failed(let message):
            phase = .failed(message)
        }
        // A list copied in Windows during the copy is offered now.
        if let queued {
            self.queued = nil
            adopt(queued.files, from: queued.client)
            copyToMacClipboardIfSmall()
        }
    }

    func reveal() {
        guard case .finished(_, let items, _) = phase else { return }
        NSWorkspace.shared.activateFileViewerSelecting(items)
    }

    // MARK: The work, off the main thread

    struct Plan: Sendable {
        struct Item: Sendable {
            let index: UInt32
            let lock: UInt32
            let size: Int64          // -1 = ask the server
            let modified: Date?
            let destination: URL
            let name: String
        }
        var directories: [URL] = []
        var files: [Item] = []
        /// What was copied, as named on the Mac: shown in Finder at the end.
        var topLevel: [URL] = []
    }

    enum Outcome: Sendable {
        case done, cancelled
        case failed(String)
    }

    /// Where each entry goes. Paths come from the server: "..", "." and empty parts are
    /// dropped, so nothing can land outside the chosen folder. A top-level name already
    /// taken there gets " 2", " 3"… like a Finder copy, and everything under it follows.
    static func plan(_ files: [RDPRemoteFile], into folder: URL) -> Plan {
        var plan = Plan()
        var renamed: [String: String] = [:]
        var taken = Set<String>()
        for f in files {
            let parts = f.remotePath
                .split(whereSeparator: { $0 == "\\" || $0 == "/" })
                .map { $0.replacingOccurrences(of: ":", with: "-") }
                .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            guard let first = parts.first else { continue }
            let top: String
            if let r = renamed[first] {
                top = r
            } else {
                top = uniqueName(first, in: folder, taken: taken)
                renamed[first] = top
                taken.insert(top)
                plan.topLevel.append(folder.appendingPathComponent(top))
            }
            var url = folder.appendingPathComponent(top)
            for p in parts.dropFirst() { url.appendPathComponent(p) }
            if f.isDirectory {
                plan.directories.append(url)
            } else {
                plan.files.append(.init(index: f.index, lock: f.clipDataId, size: f.size,
                                        modified: f.modified, destination: url, name: parts.last ?? first))
            }
        }
        return plan
    }

    private static func uniqueName(_ name: String, in folder: URL, taken: Set<String>) -> String {
        let fm = FileManager.default
        func free(_ n: String) -> Bool {
            !taken.contains(n) && !fm.fileExists(atPath: folder.appendingPathComponent(n).path)
        }
        if free(name) { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var i = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            if free(candidate) { return candidate }
            i += 1
        }
    }

    nonisolated private static func run(_ plan: Plan, total: Int64?, client: RDPClient, flag: CancelFlag,
                                        report: @escaping (Phase) -> Void) -> Outcome {
        let fm = FileManager.default
        var done: Int64 = 0
        var lastReport = Date.distantPast
        do {
            for dir in plan.directories { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            for (i, item) in plan.files.enumerated() {
                if flag.isSet { return .cancelled }
                report(.running(done: done, total: total, file: item.name, index: i + 1, count: plan.files.count))
                lastReport = Date()
                try fm.createDirectory(at: item.destination.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                var size = item.size
                if size < 0 {
                    size = (try? client.remoteFileSize(index: item.index, lock: item.lock).int64Value) ?? -1
                }
                // Into a hidden ".part" file first: a cancelled or broken copy never looks finished.
                let part = item.destination.deletingLastPathComponent()
                    .appendingPathComponent(".\(item.destination.lastPathComponent).part")
                try? fm.removeItem(at: part)
                guard fm.createFile(atPath: part.path, contents: nil) else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: part.path])
                }
                let handle = try FileHandle(forWritingTo: part)
                var offset: UInt64 = 0
                do {
                    while size < 0 || offset < UInt64(size) {
                        if flag.isSet { break }
                        let want = size < 0 ? chunk : UInt32(min(UInt64(chunk), UInt64(size) - offset))
                        let data = try client.readRemoteFile(index: item.index, offset: offset,
                                                             length: want, lock: item.lock)
                        if data.isEmpty { break }
                        try handle.write(contentsOf: data)
                        offset += UInt64(data.count)
                        done += Int64(data.count)
                        if Date().timeIntervalSince(lastReport) > 0.15 {
                            report(.running(done: done, total: total, file: item.name,
                                            index: i + 1, count: plan.files.count))
                            lastReport = Date()
                        }
                        if size < 0 && data.count < Int(want) { break }   // short read: the end
                    }
                    try handle.close()
                } catch {
                    try? handle.close()
                    try? fm.removeItem(at: part)
                    throw error
                }
                if flag.isSet { try? fm.removeItem(at: part); return .cancelled }
                if size >= 0 && offset < UInt64(size) {
                    try? fm.removeItem(at: part)
                    return .failed(L("Files.Truncated", item.name))
                }
                if fm.fileExists(atPath: item.destination.path) { try fm.removeItem(at: item.destination) }
                try fm.moveItem(at: part, to: item.destination)
                if let date = item.modified {
                    try? fm.setAttributes([.modificationDate: date], ofItemAtPath: item.destination.path)
                }
            }
        } catch let error as NSError where error.domain == "com.arsenij.MyRemote.RemoteFiles" {
            switch error.code {
            case 11: return .failed(L("Files.Error.Timeout"))
            case 12: return .failed(L("Files.Error.Refused"))
            case 13: return .failed(L("Files.Error.Malformed"))
            default: return .failed(L("Files.Error.Unavailable"))
            }
        } catch {
            return .failed(error.localizedDescription)
        }
        return .done
    }
}

/// Set from the main thread, read by the copy between chunks.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

// MARK: - Files from Windows on the Mac clipboard

/// Puts files copied in Windows on the Mac clipboard as promises: Finder's Paste is
/// available at once, and the file URLs are handed over when something actually reads
/// them — straight away when the copy into the cache has finished, otherwise as soon as it
/// does (the app keeps running meanwhile, progress included).
@MainActor
final class RemoteClipboard: NSObject, NSPasteboardItemDataProvider {
    static let shared = RemoteClipboard()
    /// Set while the app quits: promises not kept by then are given up, not waited for.
    static var isTerminating = false

    nonisolated private static let entryType = NSPasteboard.PasteboardType("com.arsenij.MyRemote.remote-entry")
    private enum State { case pending, ready, failed }

    private var folder: URL?
    private var urls: [URL] = []
    private var state: State = .failed

    static var cacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "mRemoteARS")
            .appendingPathComponent("RemoteClipboard")
    }

    func newCacheFolder() -> URL {
        let dir = Self.cacheRoot.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// `urls`: what was copied, as it will be named inside `folder` once fetched.
    func publish(_ urls: [URL], folder: URL, client: RDPClient) {
        let items = urls.indices.map { i -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setString(String(i), forType: Self.entryType)
            item.setDataProvider(self, forTypes: [.fileURL])
            return item
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(items)
        // Our own write: not to be offered back to Windows as a Mac copy.
        client.noteOwnPasteboardWrite()
        let previous = self.folder
        self.folder = folder
        self.urls = urls
        state = .pending
        // The clipboard no longer points into the previous copy.
        if let previous, previous != folder { try? FileManager.default.removeItem(at: previous) }
    }

    func markReady(_ folder: URL) { if folder == self.folder { state = .ready } }
    func markFailed(_ folder: URL) { if folder == self.folder { state = .failed } }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                                provideDataForType type: NSPasteboard.PasteboardType) {
        MainActor.assumeIsolated { provide(item, type: type) }
    }

    nonisolated func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}

    private func provide(_ item: NSPasteboardItem, type: NSPasteboard.PasteboardType) {
        guard type == .fileURL, let s = item.string(forType: Self.entryType), let i = Int(s),
              urls.indices.contains(i) else { return }
        let url = urls[i]
        let deadline = Date().addingTimeInterval(30 * 60)
        while state == .pending, !Self.isTerminating, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        guard state == .ready, FileManager.default.fileExists(atPath: url.path) else { return }
        item.setString(url.absoluteString, forType: .fileURL)
    }

    /// At launch: copies left from earlier runs go, except the one the clipboard still
    /// points into (it survives quitting once its files have arrived).
    static func cleanCache() {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: cacheRoot, includingPropertiesForKeys: nil) else { return }
        var keep = Set<String>()
        let pb = NSPasteboard.general
        if pb.types?.contains(.fileURL) == true,
           let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for u in urls { keep.insert(u.deletingLastPathComponent().standardizedFileURL.path) }
        }
        for d in dirs where !keep.contains(d.standardizedFileURL.path) { try? fm.removeItem(at: d) }
    }
}
