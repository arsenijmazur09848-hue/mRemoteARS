#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# mRemoteARS — based on mRemoteNXT, Copyright (c) 2026 Razvan Cremenescu
# Modifications Copyright (c) 2026 Arsenij Mazur
#
# Builds a self-contained mRemoteARS.app + .dmg that runs without Homebrew.
#
#  1. xcodebuild Release -> mRemoteARS.app linked to /opt/homebrew/... dylibs
#  2. Copy every Homebrew dylib it needs (recursively) into Contents/Frameworks and
#     rewrite the install names, so the bundle depends on nothing outside itself.
#  3. Sign: with a Developer ID (hardened runtime + entitlements) when DEVELOPER_ID names
#     one in your keychain, otherwise ad-hoc.
#  4. Wrap into a drag-to-Applications .dmg; with a Developer ID and NOTARY_PROFILE set,
#     notarize and staple it.
#
# Usage: ./build/package.sh [version]          (version defaults to v0.1.0)
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)" ./build/package.sh v0.2.0
#   NOTARY_PROFILE=<keychain profile from `xcrun notarytool store-credentials`>
#
# Output: .dist/mRemoteARS-<version>.dmg

set -euo pipefail

VERSION="${1:-v0.1.0}"
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_ROOT/.build-release"
DIST_DIR="$PROJECT_ROOT/.dist"
APP_NAME="mRemoteARS"
DMG_NAME="${APP_NAME}-${VERSION}.dmg"
ENTITLEMENTS="$PROJECT_ROOT/App/mRemoteARS.entitlements"   # written by xcodegen

DEVELOPER_ID="${DEVELOPER_ID:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

SIGN_MODE="adhoc"
if [ "$DEVELOPER_ID" != "-" ] && \
   security find-identity -v -p codesigning | grep -qF "$DEVELOPER_ID"; then
    SIGN_MODE="developer-id"
fi

cd "$PROJECT_ROOT"

echo "==> Cleaning previous output"
# Retried: a Finder window looking at the folder can drop a .DS_Store into it mid-delete.
for _ in 1 2 3; do
    rm -rf "${BUILD_DIR:?}" "${DIST_DIR:?}" 2>/dev/null && break
done
rm -rf "${BUILD_DIR:?}" "${DIST_DIR:?}"
mkdir -p "$DIST_DIR"

echo "==> Generating Xcode project"
xcodegen generate >/dev/null

echo "==> Building Release (sign mode: $SIGN_MODE)"
# Built ad-hoc; the real signature is applied after the install_name_tool surgery.
xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" \
  -configuration Release -derivedDataPath "$BUILD_DIR" \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES \
  build >/dev/null

APP="$BUILD_DIR/Build/Products/Release/$APP_NAME.app"
[ -d "$APP" ] || { echo "ERROR: built app not found at $APP"; exit 1; }
echo "    Built: $APP"

cp -R "$APP" "$DIST_DIR/$APP_NAME.app"
APP="$DIST_DIR/$APP_NAME.app"
FRAMEWORKS="$APP/Contents/Frameworks"
MAIN_BIN="$APP/Contents/MacOS/$APP_NAME"
mkdir -p "$FRAMEWORKS"

echo "==> Bundling Homebrew dylibs (recursive)"

is_external() {
  case "$1" in
    /opt/homebrew/*|/usr/local/*) return 0 ;;
    *) return 1 ;;
  esac
}

resolve() { python3 -c "import os,sys;print(os.path.realpath(sys.argv[1]))" "$1"; }

# bash 3.2 on macOS has no associative arrays: plain files as sets.
SEEN_FILE="$(mktemp -t ars_seen.XXXXXX)"
QUEUE_FILE="$(mktemp -t ars_queue.XXXXXX)"
trap 'rm -f "${SEEN_FILE:?}" "${QUEUE_FILE:?}"' EXIT

mark_seen() { echo "$1" >> "$SEEN_FILE"; }
is_seen()   { grep -Fxq "$1" "$SEEN_FILE" 2>/dev/null; }

seed_from() {
  local line dep real
  while IFS= read -r line; do
    dep="$(echo "$line" | awk '{print $1}')"
    if is_external "$dep"; then
      real="$(resolve "$dep")"
      if ! is_seen "$real"; then
        mark_seen "$real"
        echo "$real" >> "$QUEUE_FILE"
      fi
    fi
  done < <(otool -L "$1" | tail -n +2)
}

seed_from "$MAIN_BIN"
processed=0
while :; do
  total=$(wc -l < "$QUEUE_FILE" | tr -d ' ')
  [ "$processed" -ge "$total" ] && break
  processed=$((processed+1))
  seed_from "$(sed -n "${processed}p" "$QUEUE_FILE")"
done
echo "    Found $(wc -l < "$QUEUE_FILE" | tr -d ' ') external dylibs"

while IFS= read -r src; do
  base="$(basename "$src")"
  if [ ! -f "$FRAMEWORKS/$base" ]; then
    cp "$src" "$FRAMEWORKS/$base"
    chmod u+w "$FRAMEWORKS/$base"
  fi
done < "$QUEUE_FILE"

# OpenSSL's legacy provider is loaded at runtime (MD4 for NTLM against non-domain Windows
# hosts), so the resolver above never sees it. RDPClient.initCrypto points OpenSSL at
# Contents/Frameworks when it finds it there.
OSSL_LEGACY_SRC="$(resolve /opt/homebrew/lib/ossl-modules/legacy.dylib)"
if [ -f "$OSSL_LEGACY_SRC" ]; then
  cp "$OSSL_LEGACY_SRC" "$FRAMEWORKS/legacy.dylib"
  chmod u+w "$FRAMEWORKS/legacy.dylib"
  echo "    Bundled OpenSSL legacy provider"
else
  echo "ERROR: /opt/homebrew/lib/ossl-modules/legacy.dylib not found (brew install openssl@3)."
  echo "       Without it RDP sign-in to non-domain Windows hosts fails."
  exit 1
fi

echo "==> Rewriting install names"
for lib in "$FRAMEWORKS"/*.dylib; do
  base="$(basename "$lib")"
  install_name_tool -id "@rpath/$base" "$lib" 2>/dev/null || true
  while IFS= read -r line; do
    dep="$(echo "$line" | awk '{print $1}')"
    [ "$dep" = "$lib" ] && continue
    if is_external "$dep"; then
      install_name_tool -change "$dep" "@rpath/$(basename "$(resolve "$dep")")" "$lib" 2>/dev/null || true
    fi
  done < <(otool -L "$lib" | tail -n +2)
done

while IFS= read -r line; do
  dep="$(echo "$line" | awk '{print $1}')"
  if is_external "$dep"; then
    install_name_tool -change "$dep" "@rpath/$(basename "$(resolve "$dep")")" "$MAIN_BIN" 2>/dev/null || true
  fi
done < <(otool -L "$MAIN_BIN" | tail -n +2)

EXISTING_RPATHS="$(otool -l "$MAIN_BIN" | awk '/LC_RPATH/{flag=1;next} flag && /path /{print $2; flag=0}')"
for rp in $EXISTING_RPATHS; do
  case "$rp" in
    /opt/homebrew/*|/usr/local/*) install_name_tool -delete_rpath "$rp" "$MAIN_BIN" 2>/dev/null || true ;;
  esac
done
if ! echo "$EXISTING_RPATHS" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$MAIN_BIN"
fi

echo "==> Checking that nothing still points at Homebrew"
for bin in "$MAIN_BIN" "$FRAMEWORKS"/*.dylib; do
  LEAKS="$(otool -L "$bin" | tail -n +2 | awk '{print $1}' | grep -E '^/opt/|^/usr/local/' || true)"
  if [ -n "$LEAKS" ]; then
    echo "ERROR: $(basename "$bin") still references Homebrew paths:"
    echo "$LEAKS"
    exit 1
  fi
done
echo "    OK — bundle is self-contained"

if [ "$SIGN_MODE" = "developer-id" ]; then
    echo "==> Signing with Developer ID + hardened runtime"
    # Inside-out: every bundled dylib, then the binary, then the bundle.
    for lib in "$FRAMEWORKS"/*.dylib; do
        codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp "$lib"
    done
    codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
             --entitlements "$ENTITLEMENTS" "$MAIN_BIN"
    codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
             --entitlements "$ENTITLEMENTS" "$APP"
    codesign --verify --deep --strict --verbose=2 "$APP"
else
    echo "==> Signing ad-hoc (no Developer ID)"
    codesign --force --deep --sign - "$APP" 2>/dev/null
fi

echo "==> Building .dmg"
DMG_STAGE="$DIST_DIR/dmg_stage"
mkdir -p "$DMG_STAGE"
cp -R "$APP" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
if [ "$SIGN_MODE" = "adhoc" ]; then
    cat > "$DMG_STAGE/INSTALL.txt" <<EOF
mRemoteARS — install

1. Drag mRemoteARS.app onto the Applications shortcut.
2. The app is ad-hoc signed (no paid Apple Developer ID), so Gatekeeper blocks the
   first launch. Clear it once in Terminal:

       xattr -dr com.apple.quarantine /Applications/mRemoteARS.app

3. Open mRemoteARS from Applications.

License: GPL-2.0-or-later. Sources: https://github.com/arsenijmazur09848-hue/mRemoteARS
EOF
fi
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DIST_DIR/$DMG_NAME" >/dev/null
rm -rf "${DMG_STAGE:?}"

if [ "$SIGN_MODE" = "developer-id" ]; then
    codesign --force --sign "$DEVELOPER_ID" --timestamp "$DIST_DIR/$DMG_NAME"
    if [ -n "$NOTARY_PROFILE" ]; then
        echo "==> Notarizing (a few minutes)"
        xcrun notarytool submit "$DIST_DIR/$DMG_NAME" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DIST_DIR/$DMG_NAME"
        spctl --assess --type open --context context:primary-signature -vv "$DIST_DIR/$DMG_NAME"
    else
        echo "    NOTARY_PROFILE not set — signed, not notarized."
    fi
fi

echo ""
echo "==> Done (sign mode: $SIGN_MODE)"
echo "    DMG: $DIST_DIR/$DMG_NAME ($(du -h "$DIST_DIR/$DMG_NAME" | cut -f1))"
