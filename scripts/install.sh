#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright © 2026 Aarne Aarebye
# Installs the latest released SIP Phone into /Applications, on this Mac or on another one over SSH. The DMG and the
# app must pass Gatekeeper and be signed by the project's team before the installed app is touched.
# A running SIP Phone is stopped first: this ends any call and the VPN the app started.
#
# Usage: scripts/install.sh [user@host] [--help]
#   (no argument)  Install on this Mac.
#   user@host      Install on that Mac over SSH (turn on System Settings > General > Sharing > Remote Login there).
#                  The user needs to be an administrator. Do not use a connection that runs through that Mac's own
#                  SIP Phone VPN. Opening the app afterwards works only if the user is logged in on its desktop.
#   -h, --help     Show this help.
set -euo pipefail

# Everything runs inside functions called on the last line, so that over SSH (script on stdin) the whole file is read
# before anything runs.
TEAM_ID="LKF7C4WS72"
URL="https://github.com/AarneAarebye/sip-phone/releases/latest/download/SipPhone.dmg"
APP_NAME="SipPhone"
TARGET="/Applications/$APP_NAME.app"
WORK="" MOUNTED=0

step() { printf '\n==> %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

cleanup() {
  if [ "$MOUNTED" -eq 1 ]; then hdiutil detach -quiet "$WORK/mnt" || true; fi
  if [ -n "$WORK" ]; then rm -rf "$WORK/$APP_NAME.dmg"; rmdir "$WORK/mnt" "$WORK" 2>/dev/null || true; fi
  rm -rf "$TARGET.new"
}

signed_by_team() {   # $1 = path; the signature must be intact and from TEAM_ID
  codesign --verify --deep --strict "$1" || return 1
  # Not piped into grep -q: it stops reading at the match, codesign then dies writing and pipefail reports a failure.
  local info; info="$(codesign -dv "$1" 2>&1)" || return 1
  grep -qx "TeamIdentifier=$TEAM_ID" <<<"$info"
}

install_here() {
  [ "$(uname -s)" = "Darwin" ] || die "This installs a macOS app; run it on a Mac or pass user@host."
  trap cleanup EXIT
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/sipphone-install.XXXXXX")"
  local dmg="$WORK/$APP_NAME.dmg" app="$WORK/mnt/$APP_NAME.app"

  step "Downloading the latest release"
  curl -fL --proto '=https' --proto-redir '=https' -o "$dmg" "$URL" || die "Download failed."

  step "Checking the download"
  spctl -a -t open --context context:primary-signature "$dmg" || die "Gatekeeper rejects the DMG."
  signed_by_team "$dmg" || die "The DMG is not signed by team $TEAM_ID."
  mkdir "$WORK/mnt"
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$WORK/mnt" "$dmg" || die "Could not open the DMG."
  MOUNTED=1
  [ -d "$app" ] || die "$APP_NAME.app is not in the DMG."
  signed_by_team "$app" || die "The app is not signed by team $TEAM_ID."
  spctl -a -t exec "$app" || die "Gatekeeper rejects the app."
  local version
  version="$(defaults read "$app/Contents/Info" CFBundleShortVersionString) ($(defaults read "$app/Contents/Info" CFBundleVersion))"

  step "Copying SIP Phone $version"
  rm -rf "$TARGET.new"
  ditto "$app" "$TARGET.new" || die "Could not write to /Applications (is this user an administrator?)."

  if pgrep -x "$APP_NAME" >/dev/null; then
    step "Stopping the running SIP Phone"
    pkill -x "$APP_NAME" || true
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -x "$APP_NAME" >/dev/null || break
      sleep 1
    done
    if pgrep -x "$APP_NAME" >/dev/null; then die "SIP Phone is still running; quit it and run this again."; fi
  fi

  rm -rf "$TARGET" || die "Could not remove the old app at $TARGET."
  mv "$TARGET.new" "$TARGET"
  printf '\nInstalled SIP Phone %s in /Applications.\n' "$version"

  step "Opening the app"
  open "$TARGET" || echo "Could not open it from here: start SIP Phone on that Mac."
  echo "If macOS asks, enable the VPN extension: System Settings > General > Login Items & Extensions > Network Extensions."
}

main() {
  case "$#" in
    0) install_here ;;
    1)
      case "$1" in
        -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0" ;;
        -*) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
        *)
          step "Installing on $1 over SSH"
          ssh -- "$1" 'bash -s' < "$0" ;;
      esac ;;
    *) echo "Too many arguments (see --help)" >&2; exit 2 ;;
  esac
}

main "$@"
