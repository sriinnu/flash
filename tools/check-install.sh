#!/bin/bash
#
# check-install.sh — read-only health check of an installed Flash.app.
#
#   make check-install                  # /Applications/Flash.app
#   tools/check-install.sh /path/Flash.app
#
# Prints the version, the signature, the notarization ticket, the quarantine
# flag and whether Flash is running, then exits non-zero on anything that can
# stop Flash from launching.
#
# Why the quarantine flag matters: on 2026-12-07, after a macOS 27.2 update,
# Gatekeeper re-checked Flash at login, its notarization lookup failed
# ("Error checking with notarization daemon: 3") and it showed "Move to Trash"
# and killed Flash. Flash's quarantine flag was 0181: quarantined, but never
# approved by a user (bit 0x40 unset). Apps from the same team whose flag had
# the bit (01c1), or that carried no quarantine at all, passed the same check
# at the same moment. See TODO.md, "Known gotchas".
#
# This script changes nothing. It never removes the quarantine flag.

set -u
APP="${1:-/Applications/Flash.app}"
problems=0
say()  { printf '  %-13s %s\n' "$1" "$2"; }
bad()  { say "$1" "✗ $2"; problems=$((problems + 1)); }

[[ -d "$APP" ]] || { echo "no app at $APP"; exit 2; }
echo "$APP"

plist="$APP/Contents/Info.plist"
say version "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null) (build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist" 2>/dev/null))"

# Signature: who signed it, and does it still verify.
authority="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
if codesign --verify --deep --strict "$APP" 2>/dev/null; then
    say signature "✓ ${authority:-ad-hoc}"
else
    bad signature "does not verify (${authority:-unsigned})"
fi
[[ "$authority" == "Developer ID Application:"* ]] || bad "signed by" "not Developer ID: a local build, not a release"

# Notarization: a stapled ticket, and Gatekeeper's own verdict.
if xcrun stapler validate "$APP" >/dev/null 2>&1; then
    say ticket "✓ stapled"
else
    bad ticket "no stapled notarization ticket"
fi
verdict="$(spctl -a -vv -t exec "$APP" 2>&1 | sed -n 's/^source=//p')"
if spctl -a -t exec "$APP" 2>/dev/null; then
    say gatekeeper "✓ ${verdict}"
else
    bad gatekeeper "rejects it (${verdict:-no verdict})"
fi

# Quarantine: absent, approved (0x40 set) or pending (0x40 unset).
if q="$(xattr -p com.apple.quarantine "$APP" 2>/dev/null)"; then
    flags="${q%%;*}"
    if (( 16#$flags & 0x40 )); then
        say quarantine "✓ $flags, approved"
    else
        bad quarantine "$flags, never approved: Gatekeeper may block it after a macOS update or reboot"
        echo "                If macOS ever says it can't open Flash, don't press Move to Trash:"
        echo "                press Done, then System Settings → Privacy & Security → Open Anyway."
    fi
else
    say quarantine "none"
fi

if pgrep -x Flash >/dev/null; then say running "✓ pid $(pgrep -x Flash | head -1)"; else say running "no"; fi

(( problems == 0 )) && echo "ok" || echo "$problems problem(s)"
exit $(( problems > 0 ))
