# shellcheck shell=bash
# Developer ID signing shared by scripts/release.sh and `make deploy`; source it, then call the functions.

# sign_identity prints AGTERM_SIGN_IDENTITY, else the first Developer ID Application identity in the
# keychain, else nothing.
sign_identity() {
  if [ -n "${AGTERM_SIGN_IDENTITY:-}" ]; then
    echo "$AGTERM_SIGN_IDENTITY"
    return
  fi
  security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}'
}

# sign_app signs the app at $1 with identity $2, inside-out, timestamped as notarization requires.
# callers need errexit so a failed nested sign stops the install.
sign_app() {
  local app="$1" id="$2" helper nested
  local entitlements
  entitlements="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/agterm/agterm.entitlements"
  for helper in agtermctl zmx agterm-session-host; do
    codesign --force --options runtime --timestamp --sign "$id" "$app/Contents/MacOS/$helper"
  done
  # sign Sparkle's executables before the framework that holds them; library validation needs it on the app's team
  local sparkle="$app/Contents/Frameworks/Sparkle.framework"
  for nested in "$sparkle/Versions/B/XPCServices/Installer.xpc" "$sparkle/Versions/B/XPCServices/Downloader.xpc" \
    "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle"; do
    codesign --force --options runtime --timestamp --sign "$id" "$nested"
  done
  # never --deep here: it would stamp the app's TCC entitlements onto the standalone helpers
  codesign --force --options runtime --timestamp --entitlements "$entitlements" --sign "$id" "$app"
  codesign --verify --deep --strict "$app"
  for helper in agtermctl zmx agterm-session-host; do
    if grep -q 'com.apple.security' <<<"$(codesign -d --entitlements - "$app/Contents/MacOS/$helper" 2>/dev/null)"; then
      echo "$helper carries entitlements: --deep must not be used on the app sign" >&2
      return 1
    fi
  done
  if grep -q 'com.apple.security.cs.' <<<"$(codesign -d --entitlements - "$app" 2>/dev/null)"; then
    echo "the Developer ID app carries a hardened-runtime exception; it must be signed with agterm.entitlements" >&2
    return 1
  fi
}
