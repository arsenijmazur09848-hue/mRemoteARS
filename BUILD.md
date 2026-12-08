# Building mRemoteARS

## Once

```bash
brew install xcodegen
```

(From stage 3 on you'll also need `brew install freerdp`.)

## Generate the project and build

```bash
cd ~/Desktop/MyRemote
xcodegen generate          # creates mRemoteARS.xcodeproj from project.yml
open mRemoteARS.xcodeproj  # then ⌘R
```

Run `xcodegen generate` again whenever you add or remove files: the .xcodeproj is
generated, not kept in git.

## Core tests (no Xcode project needed)

```bash
swift test
```

Checks that the demo file survives parse → save → parse unchanged, byte for byte, and
that passwords encrypt and decrypt.
