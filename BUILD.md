# Building mRemoteARS

## Once

Homebrew first, if `brew` is not found (https://brew.sh):

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
eval "$(/opt/homebrew/bin/brew shellenv)"
```

Then:

```bash
brew install xcodegen freerdp openssl@3
```

`freerdp` provides FreeRDP 3 (`libfreerdp3`, `libfreerdp-client3`, `libwinpr3`) under
`/opt/homebrew/opt/freerdp`; `openssl@3` provides the headers FreeRDP includes. The paths are
set in `project.yml`.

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

## Known build issues

- **`'freerdp/freerdp.h' file not found`** — `brew install freerdp`, then check
  `ls /opt/homebrew/opt/freerdp/include/freerdp3/freerdp/freerdp.h`.
- **`dylib built for newer macOS` warnings** — harmless: Homebrew builds for the latest macOS.
- **Metal Toolchain not found** (Xcode 26) — `xcodebuild -downloadComponent MetalToolchain`.
