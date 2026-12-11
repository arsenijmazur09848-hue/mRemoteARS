# mRemoteARS

**English** · [Русский](README.ru.md)

mRemoteARS is a native macOS client for **SSH** and **RDP** connections that works
directly with the `confCons.xml` file of [mRemoteNG](https://mremoteng.org), the popular
connection manager for Windows. Open the same file you use on Windows, connect to your
servers from a Mac, edit the tree and save it back — passwords stay encrypted the way
mRemoteNG expects, and the file keeps working on both systems.

It is written in Swift and SwiftUI, with sessions in tabs and panels, and needs no
Wine, no virtual machine and no Electron.

> mRemoteARS is a rewrite of [mRemoteNXT](https://github.com/cremenescu/mRemoteNXT) by
> Razvan Cremenescu and is distributed under the same licence, GPL-2.0-or-later
> (see [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE)).

---

## Contents

- [Why mRemoteARS](#why-mremotears)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Getting started](#getting-started)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Wake-on-LAN](#wake-on-lan)
- [Compatibility with mRemoteNG](#compatibility-with-mremoteng)
- [Security](#security)
- [Known limitations](#known-limitations)
- [Project layout](#project-layout)
- [Development](#development)
- [Licence and credits](#licence-and-credits)

---

## Why mRemoteARS

Teams that manage Windows and Linux machines often keep their connections in a single
mRemoteNG file on a shared drive. On a Mac that file is usually of no use: mRemoteNG does
not run on macOS, and other clients cannot read its encrypted passwords. mRemoteARS
closes that gap: it reads and writes `confCons.xml` in mRemoteNG's own format, so the
same file can be opened in mRemoteNG on Windows and in mRemoteARS on a Mac, in turn.

## Features

### The connection file
- Opens, edits and saves mRemoteNG `confCons.xml` files: folders, settings inherited
  from parent folders, descriptions, icons and panels.
- Passwords are decrypted and encrypted with mRemoteNG's own scheme (AES-GCM, PBKDF2).
  Files protected with a **master password** are supported; the password can be
  remembered in the macOS Keychain.
- Attributes and protocols mRemoteARS does not use (Telnet, VNC, HTTP…) are kept as they
  are and written back unchanged, so nothing is lost when the file goes back to Windows.
- A backup before each save, and optional autosave.
- Search by name, host or description; drag and drop to reorganise the tree;
  duplicate connections and folders.
- Import from **.rdp files** and from **Royal TS** documents.

### SSH and SFTP
- SSH sessions in a full terminal (SwiftTerm): colours, mouse, `htop`, `mc`, `vim` and
  other full-screen programs work as expected.
- Uses the system `ssh`, so your `~/.ssh/config`, keys and agent apply as usual. A stored
  password is typed in automatically when the server asks for it.
- **Jump hosts**: reach a server through one or more bastions (`ssh -J`), picked from
  the tree.
- An **SFTP** session for any SSH connection in one click.
- Terminal colour themes (Solarized, Dracula, Nord and more), font size, scrollback,
  copy on select, Option as Meta.

### RDP (Remote Desktop)
- Built on **FreeRDP 3**: Windows desktops and servers, including RD Gateway.
- The remote desktop follows the window size while connected; sharp Retina rendering,
  or half resolution for slow links.
- Clipboard for text and images in both directions; a local folder can be shared with
  the remote machine as a drive.
- The Mac keyboard behaves the Windows way: ⌘ can act as Ctrl, ⌥ as Alt, keyboard
  layouts are mapped to their Windows equivalents, and Ctrl+Alt+Del is a menu item.
- Opens `.rdp` files and `rdp://` links straight from Finder or a browser.
- Clear messages instead of hanging: if the server does not answer within 30 seconds,
  or a password is missing, the tab says so (and asks for the password).

### Working with sessions
- Tabs grouped into **panels**, as in mRemoteNG; the tabs that were open come back at
  the next launch.
- **Separate windows**: take any session out of the tab bar into a window of its own
  (for a second monitor, say) and put it back, without reconnecting.
- **Full-screen session**: the main window shows only the remote screen or terminal,
  with no sidebar or tab bar.
- Reconnect, duplicate, rename and reorder tabs.

### Wake-on-LAN
- Switches a computer on before connecting and connects as soon as it has booted.
  See [Wake-on-LAN](#wake-on-lan) below.

### External tools
- Run your own command lines against a connection (`ping`, `traceroute`, scripts…)
  with macros such as `%Hostname%`, `%Port%`, `%Username%`, `%Password%`.
- mRemoteNG "external application" (IntApp) connections run the matching tool.

### Interface
- English and Russian.
- Native macOS look in light and dark appearance.

## Requirements

- macOS 14 Sonoma or later.
- A Mac with Apple Silicon (the build expects Homebrew in `/opt/homebrew`).
- To build from source: Xcode 16 or later, [Homebrew](https://brew.sh), `xcodegen`,
  `freerdp` and `openssl@3`.

## Installation

### Ready-made app

When a release is published, download the `.dmg` from the
[Releases](../../releases) page, open it and drag **mRemoteARS** to *Applications*.
The app is self-contained: FreeRDP is bundled inside, Homebrew is not needed.

Release builds are not notarized by Apple, so the first launch may be blocked. Open
**System Settings → Privacy & Security** and press **Open Anyway** next to mRemoteARS.

### Building from source

```bash
brew install xcodegen freerdp openssl@3
git clone https://github.com/arsenijmazur09848-hue/mRemoteARS.git
cd mRemoteARS
xcodegen generate          # creates mRemoteARS.xcodeproj from project.yml
open mRemoteARS.xcodeproj  # then Product → Run (⌘R)
```

Details, and fixes for common build errors, are in [BUILD.md](BUILD.md).

To produce a standalone `.dmg`:

```bash
./build/package.sh v0.1.0      # → .dist/mRemoteARS-v0.1.0.dmg
```

The script copies FreeRDP and its dependencies into the app bundle. Set `DEVELOPER_ID`
(and optionally `NOTARY_PROFILE`) to sign with your certificate and notarize.

## Getting started

1. **Open your file.** *File → Open…* (⌘O) and choose your `confCons.xml`. If the file
   has a master password, mRemoteARS asks for it and can keep it in the Keychain.
   No file yet? *File → New* (⇧⌘N) creates an empty one.
2. **Connect.** Double-click a connection in the sidebar, or select it and press ⌘↩.
   SSH connections can also be opened as SFTP from the context menu.
3. **Edit.** Select a connection and press ⌘E: name, host, port, protocol, credentials,
   jump host, RDP options and Wake-on-LAN. New connection — ⌘N, new folder — ⌥⌘N.
4. **Save.** ⌘S writes the file back; the previous version is kept as a backup.

## Keyboard shortcuts

| Action | Shortcut |
|---|---|
| Open file | ⌘O |
| New file | ⇧⌘N |
| Save | ⌘S |
| New connection / new folder | ⌘N / ⌥⌘N |
| Edit / duplicate connection | ⌘E / ⌘D |
| Connect to the selected connection | ⌘↩ |
| Reconnect | ⌘R |
| Close tab | ⌘W |
| Next / previous tab | ⇧⌘] / ⇧⌘[ |
| Open the session in a separate window | ⇧⌘D |
| Full-screen session | ⇧⌘F |
| Terminal font bigger / smaller / default | ⌘= / ⌘- / ⌘0 |

In an RDP session other ⌘ combinations go to Windows (⌘C becomes Ctrl+C and so on);
the shortcuts above, and ⌘Q, ⌘H, ⌘M and ⌘`, stay with the Mac.

## Wake-on-LAN

mRemoteARS can switch a computer on over the network before connecting to it.

**How it works.** When you connect, the app checks whether the computer's RDP or SSH
port answers. If it does not, the app sends a Wake-on-LAN "magic packet", shows a
waiting screen in the tab and connects by itself as soon as the port opens. It waits up
to three minutes and repeats the packet every 20 seconds; *Connect Now* and *Cancel*
are available meanwhile. *Wake Up* in a connection's context menu only switches the
computer on. Tabs restored at launch never wake machines by themselves.

**Setting up a connection.** *Edit connection → Wake-on-LAN*: enter the MAC address of
the computer's network card (or press **Detect** while the computer is on and on the
same network), leave *Send to* empty on your local network, and turn on
**Wake before connecting**.

**Setting up a Windows PC** (once):
1. In BIOS/UEFI enable *Wake on LAN* (also called *Power On By PCI-E* or *Resume by
   LAN*) and disable *ErP/EuP*.
2. In *Device Manager → network adapter → Properties*: on *Power Management* allow the
   device to wake the computer with a magic packet only; on *Advanced* set
   *Wake on Magic Packet* to *Enabled*.
3. Turn off *Fast Startup* (*Control Panel → Power Options → Choose what the power
   buttons do*).
4. Connect the computer by cable and give it a fixed IP address in the router.

The magic packet only travels within one local network. To wake a computer over the
internet, use your router's own wake-up feature, or forward UDP port 9 and put the
router's address in *Send to*.

## Compatibility with mRemoteNG

- Files are read and written in the current mRemoteNG format (`ConfVersion` 2.6).
  A file opened and saved without changes stays the same.
- Passwords are encrypted with the file's own settings (cipher mode, key-derivation
  iterations), so mRemoteNG on Windows opens them as usual.
- A few settings mRemoteNG has no place for are stored as extra attributes on the
  connection: the jump host (`NXTJumpConnectionId`) and Wake-on-LAN
  (`ARSWakeMAC`, `ARSWakeBroadcast`, `ARSWakeOnConnect`). mRemoteNG ignores them, and
  drops them if the file is saved from mRemoteNG on Windows.
- Connections with other protocols (Telnet, VNC, HTTP, ICA…) are shown in the tree as
  unsupported and stay in the file untouched.

## Security

- Passwords are never written to logs or put on command lines: SSH passwords are typed
  into the terminal when the server asks for them, RDP passwords are handed to FreeRDP
  in memory.
- Master passwords are kept only in the macOS Keychain, never in preference files.
- `confCons.xml` and backup files are excluded from this repository by `.gitignore`;
  keep your own connection files out of public repositories.
- If you open RDP to the internet, use long passwords or, better, reach your network
  through a VPN.

## Known limitations

- **Remote file clipboard** (copying files in Windows and pasting them in Finder) is not
  implemented yet: it needs a signing identity from a paid Apple Developer account.
- Only SSH and RDP are supported; other protocols are kept in the file but cannot be
  opened.
- Windows Home editions do not accept RDP connections out of the box; use SSH
  (OpenSSH Server is built into Windows) or a Pro edition.
- The build scripts assume Apple Silicon and Homebrew in `/opt/homebrew`.

## Project layout

```
Sources/MRCore/        model, confCons.xml parser and serializer, crypto,
                       Royal TS and .rdp import, Wake-on-LAN (no UI, covered by tests)
Tests/MRCoreTests/     round-trip, crypto and Wake-on-LAN tests  →  swift test
App/
  mRemoteARSApp.swift  entry point, windows, menus, quit guard
  Stores/              DocumentStore (the file), ConnectionTree (sidebar), Preferences
  Sessions/            SessionManager (tabs, panels, windows, restore, wake-up),
                       TerminalSession (ssh / sftp / tools), RDPSession (desktop, keyboard,
                       mouse), RDPLinks (.rdp / rdp://), ExternalTools, TerminalThemes
  RDP/                 FreeRDP core in C, Objective-C wrapper, Windows keyboard layouts
  Views/               main window, sidebar, workspace and tabs, connection editor,
                       master-password sheets, settings
  Support/             localisation, icons, Keychain, alerts
  Resources/           English and Russian strings, mRemoteNG icons, app icon
build/package.sh       builds a self-contained, optionally signed and notarized .dmg
project.yml            XcodeGen spec → mRemoteARS.xcodeproj (generated, not in git)
```

## Development

- `swift test` runs the core tests without Xcode: a demo file must survive
  parse → save → parse unchanged, passwords must encrypt and decrypt, and the
  Wake-on-LAN packet must have the right layout.
- Run `xcodegen generate` again after adding or removing files: the Xcode project is
  generated from `project.yml` and is not kept in git.
- SwiftTerm is pinned to 1.18.0 on purpose: later versions add a build plugin that Xcode
  asks to trust on every machine.

Bug reports and pull requests are welcome.

## Licence and credits

mRemoteARS is free software under the **GNU General Public License v2.0 or later**.

- Based on [mRemoteNXT](https://github.com/cremenescu/mRemoteNXT) © Razvan Cremenescu.
- Compatible with the file format of [mRemoteNG](https://mremoteng.org).
- Uses [FreeRDP](https://www.freerdp.com) (Apache 2.0),
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT) and Windows keyboard
  layout data from the [Unicode CLDR](https://github.com/unicode-org/cldr)
  (Unicode License v3).

Full attributions are in [`NOTICE`](NOTICE).
