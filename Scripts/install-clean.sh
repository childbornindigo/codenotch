#!/bin/bash
# install-clean.sh — install one Codenotch and delete every other copy.
#
# Why: the MacBook has accumulated several Codenotch.app bundles (Downloads,
# ~/Applications, /Applications, old build output). LaunchServices then shows
# several "Codenotch" entries and `open -a` picks whichever it registered last.
# This script removes every bundle with the same CFBundleIdentifier, installs
# the freshly built one, re-registers it, and relaunches it.
#
# Usage: Scripts/install-clean.sh [--dry-run] <path-to-Codenotch.app>
#        (make install-clean builds first and calls this)
set -u

BUNDLE_ID="com.vinz.codenotch"
APP_NAME="Codenotch.app"
DRY=0
if [ "${1:-}" = "--dry-run" ]; then DRY=1; shift; fi
SRC="${1:-}"
[ -n "$SRC" ] && [ -d "$SRC" ] || { echo "usage: $0 [--dry-run] <path-to-$APP_NAME>" >&2; exit 2; }

# Where the one true copy belongs: the LaunchAgent's own path when one exists,
# otherwise /Applications.
TARGET_DIR="/Applications"
AGENT_PLIST="$HOME/Library/LaunchAgents/com.vinz.codenotch.plist"
if [ -f "$AGENT_PLIST" ]; then
  AGENT_APP="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$AGENT_PLIST" 2>/dev/null || true)"
  case "$AGENT_APP" in
    *.app/Contents/MacOS/*) TARGET_DIR="${AGENT_APP%/Contents/MacOS/*}"; TARGET_DIR="${TARGET_DIR%/*}";;
  esac
fi
TARGET="$TARGET_DIR/$APP_NAME"

# Every bundle claiming this identifier, from Spotlight plus the usual spots.
collect() {
  {
    mdfind "kMDItemCFBundleIdentifier == '$BUNDLE_ID'" 2>/dev/null
    for d in /Applications "$HOME/Applications" "$HOME/Downloads" "$HOME/Desktop" "$HOME/Documents"; do
      [ -d "$d/$APP_NAME" ] && echo "$d/$APP_NAME"
    done
    find "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 5 -name "$APP_NAME" -type d 2>/dev/null
    find "$PWD/build" -maxdepth 3 -name "$APP_NAME" -type d 2>/dev/null
  } | grep -v "^$SRC\$" | sort -u
}

DUPES="$(collect)"
if [ -n "$DUPES" ]; then
  echo "removing stale copies:"
  printf '  %s\n' $DUPES
else
  echo "no stale copies found"
fi

if [ "$DRY" = "1" ]; then
  echo "would install: $SRC -> $TARGET"
  exit 0
fi

pkill -x Codenotch 2>/dev/null || true
sleep 1

while IFS= read -r app; do
  [ -n "$app" ] || continue
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" 2>/dev/null || true
  rm -rf "$app"
done <<< "$DUPES"

mkdir -p "$TARGET_DIR"
ditto "$SRC" "$TARGET"

# Ad-hoc sign the whole bundle. The build leaves Sparkle.framework and the app
# with different identities; dyld then refuses to load the framework at launch
# ("different Team IDs"). Signing deep with one identity fixes that. A stable
# identity (Scripts/sign-local.sh) is better for keychain grants but needs a
# GUI login keychain, so it can't run over SSH.
SIGN_ID="${CODENOTCH_SIGN_IDENTITY:--}"
if [ "$SIGN_ID" = "-" ] || security find-identity -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then
  codesign --force --deep --sign "$SIGN_ID" "$TARGET" 2>&1 | tail -2 || true
else
  echo "signing identity '$SIGN_ID' not available; using ad-hoc"
  codesign --force --deep --sign - "$TARGET" 2>&1 | tail -2 || true
fi

/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" 2>/dev/null || true

# Second sweep: the build product itself is a duplicate now that TARGET exists.
LEFTOVER="$( { mdfind "kMDItemCFBundleIdentifier == '$BUNDLE_ID'" 2>/dev/null; \
  find "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 5 -name "$APP_NAME" -type d 2>/dev/null; } \
  | grep -v "^$TARGET\$" | sort -u)"
if [ -n "$LEFTOVER" ]; then
  echo "removing build-output copies:"
  while IFS= read -r app; do
    [ -n "$app" ] || continue
    echo "  $app"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" 2>/dev/null || true
    rm -rf "$app"
  done <<< "$LEFTOVER"
fi

# If a LaunchAgent exists but points somewhere else, rewrite it and reload.
if [ -f "$AGENT_PLIST" ]; then
  WANT="$TARGET/Contents/MacOS/Codenotch"
  HAVE="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$AGENT_PLIST" 2>/dev/null || true)"
  if [ "$HAVE" != "$WANT" ]; then
    /usr/libexec/PlistBuddy -c "Set :ProgramArguments:0 $WANT" "$AGENT_PLIST" 2>/dev/null \
      && echo "LaunchAgent repointed to $WANT"
    launchctl bootout "gui/$(id -u)/com.vinz.codenotch" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null || true
  fi
fi

echo "installed: $TARGET"
open "$TARGET"
