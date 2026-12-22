#!/usr/bin/env bash
# scripts/sign-local.sh — sign a local build, so that macOS can tell which app it is
#
# Usage: ./scripts/sign-local.sh BeadsTracker.app      (`make run` does this)
#
# macOS gives Local Network permission by code signature. Without one, bd can't reach a Dolt
# server on another computer ("no route to host").
#
# Signs with SIGN_ID if set, else the first Apple certificate in the keychain, else ad hoc.
# If the certificate is in a keychain that is usually locked, and its password is saved as an
# item in the login keychain, set both once and the script unlocks it (kept in .git/config):
#   git config beadstracker.signKeychain <name>.keychain-db
#   git config beadstracker.signKeychainPasswordItem <item name>
# Releases are signed by .github/workflows/release.yml instead.

set -euo pipefail

APP="${1:?Usage: $0 <app bundle>}"
KEYCHAIN=$(git config --get beadstracker.signKeychain || true)
ITEM=$(git config --get beadstracker.signKeychainPasswordItem || true)

ID="${SIGN_ID:-}"
if [ -z "$ID" ]; then
  ID=$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/Developer ID Application:|Apple Development:/ && !id { id = $2 } END { print id }' || true)
fi
if [ -z "$ID" ]; then
  echo "⚠️  No signing certificate found: using an ad hoc signature"
  ID="-"
fi

if [ "$ID" != "-" ] && [ -n "$KEYCHAIN" ] && [ -n "$ITEM" ]; then
  if ! password=$(security find-generic-password -a "$USER" -s "$ITEM" -w 2>/dev/null); then
    echo "❌ Couldn't read \"$ITEM\" from the login keychain, to unlock $KEYCHAIN" >&2
    exit 1
  fi
  # Sent on stdin, not as an argument, which other programs could see.
  password=${password//\\/\\\\}
  password=${password//\"/\\\"}
  result=$(printf 'unlock-keychain -p "%s" "%s"\n' "$password" "$KEYCHAIN" | security -i 2>&1) || true
  unset password
  if [ -n "$result" ]; then
    echo "❌ Couldn't unlock $KEYCHAIN with the password in \"$ITEM\"" >&2
    exit 1
  fi
fi

if ! codesign --force --timestamp=none --sign "$ID" "$APP"; then
  cat >&2 <<'EOF'
❌ Signing failed. For errSecInternalComponent, check that:
   - the certificate's keychain is unlocked (see the top of scripts/sign-local.sh)
   - neither it nor "Developer ID Certification Authority" has custom trust settings, which cause
     "unable to build chain": in Keychain Access, Get Info > Trust > Use System Defaults
   - codesign was allowed to use the key, if macOS asked
   Or sign without a certificate: make run SIGN_ID=-
EOF
  exit 1
fi
