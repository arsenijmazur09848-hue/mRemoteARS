# mRemoteARS

A native macOS client for SSH and RDP connections that works directly with the
`confCons.xml` file from **mRemoteNG**. It reads the file, edits it and writes it
back, encrypted passwords included.

It is a rewrite of [mRemoteNXT](https://github.com/cremenescu/mRemoteNXT) by Razvan
Cremenescu, licensed under GPL-2.0-or-later (see `LICENSE` and `NOTICE`).

## Status: stage 2 of 4

| Stage | What | State |
|---|---|---|
| 1 | `MRCore` + window with the connection tree: open / edit / save `confCons.xml`, master password, backups, autosave, .rdp import | ✅ done |
| 2 | SSH + SFTP tabs (SwiftTerm), panels, session restore, jump hosts | ✅ done |
| 3 | RDP (FreeRDP) | — |
| 4 | Remote Clipboard, External Tools, Royal TS import, packaging | — |

## Layout

```
Sources/MRCore/        model, confCons.xml parser/serializer, crypto (no UI, tested)
Tests/MRCoreTests/     round-trip and crypto tests  →  swift test
App/
  mRemoteARSApp.swift  app, menus, quit guard
  Stores/              DocumentStore (file), ConnectionTree (sidebar), Preferences
  Sessions/            SessionManager (tabs, panels, restore), TerminalSession (ssh/sftp), themes
  Views/               main window, sidebar, details, editor, master-password sheets, settings
  Support/             localization, icons, keychain, alerts
  Resources/           en + ru strings, mRemoteNG icons
project.yml            XcodeGen spec → mRemoteARS.xcodeproj
```

See BUILD.md for build instructions.
