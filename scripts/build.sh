#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright © 2026 Aarne Aarebye
# Local development build: builds PJSIP if missing, generates the Xcode project, runs the unit tests and builds the
# Debug app under build/DerivedData. For a distributable DMG use scripts/release.sh.
#
# Usage: scripts/build.sh [options]
#   --unsigned       Compile without code signing (no certificate or profiles needed; the VPN cannot work).
#   --provision      Let Xcode create or update development profiles (needs your Apple account in Xcode).
#   --skip-tests     Do not run the unit tests.
#   --rebuild-pjsip  Build the PJSIP xcframework again even if it exists.
#   --run            Open the app after a successful signed build. Quit a running SIP Phone first.
#   -h, --help       Show this help.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE="$ROOT/Packages/PhoneKit"
PJSIP="$PACKAGE/Frameworks/PJSIP.xcframework"
DERIVED="$ROOT/build/DerivedData"
APP="$DERIVED/Build/Products/Debug/SipPhone.app"

step() { printf '\n==> %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "'$1' not found. $2"; }

UNSIGNED=0 PROVISION=0 TESTS=1 REBUILD_PJSIP=0 RUN=0
for arg in "$@"; do
  case "$arg" in
    --unsigned) UNSIGNED=1 ;;
    --provision) PROVISION=1 ;;
    --skip-tests) TESTS=0 ;;
    --rebuild-pjsip) REBUILD_PJSIP=1 ;;
    --run) RUN=1 ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg (see --help)" >&2; exit 2 ;;
  esac
done
if [ "$UNSIGNED" -eq 1 ] && [ "$PROVISION" -eq 1 ]; then die "--unsigned and --provision cannot be combined."; fi
if [ "$UNSIGNED" -eq 1 ] && [ "$RUN" -eq 1 ]; then die "--run needs a signed build; drop --unsigned."; fi

step "Checking prerequisites"
need xcodebuild "Install Xcode."
need swift "Install Xcode."
need xcodegen "brew install xcodegen"
need go "brew install go (the WireGuard Go bridge is built with it)"

if [ "$REBUILD_PJSIP" -eq 1 ] || [ ! -d "$PJSIP" ]; then
  step "Building PJSIP (takes a few minutes)"
  "$ROOT/scripts/build-pjsip.sh"
fi

step "Generating the Xcode project"
(cd "$ROOT" && xcodegen)

if [ "$TESTS" -eq 1 ]; then
  step "Running unit tests"
  (cd "$PACKAGE" && swift test) || die "Unit tests failed (search the output above for 'error:')."
fi

step "Building SipPhone (Debug)"
ARGS=(-project "$ROOT/SipPhone.xcodeproj" -scheme SipPhone -configuration Debug
      -destination 'platform=macOS' -derivedDataPath "$DERIVED" -quiet)
if [ "$UNSIGNED" -eq 1 ]; then ARGS+=(CODE_SIGNING_ALLOWED=NO); fi
if [ "$PROVISION" -eq 1 ]; then ARGS+=(-allowProvisioningUpdates); fi
xcodebuild "${ARGS[@]}" build || die "Build failed. For signing errors try --provision, or --unsigned to compile only."
[ -d "$APP" ] || die "Build succeeded but $APP is missing."

printf '\nBuilt: %s\n' "$APP"
if [ "$RUN" -eq 1 ]; then
  step "Opening the app"
  open "$APP"
fi
