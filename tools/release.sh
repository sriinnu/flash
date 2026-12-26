#!/usr/bin/env bash
#
# Build a distributable Flash release: universal .app → signed → (notarized)
# → Flash-<version>.dmg + Flash-<version>.zip + SHA256SUMS in dist/.
#
#   tools/release.sh                 # build artifacts only
#   tools/release.sh --publish       # …and create the GitHub release (gh CLI)
#
# Version comes from Resources/Info.plist (CFBundleShortVersionString) — one
# source of truth. The build number is the commit count, so it only ever
# goes up. Sriinnu: bump the plist, commit, `git tag -s` + push the tag, then
# dispatch the Release workflow from it (see .github/workflows/release.yml).
# --publish refuses a tag that fails tools/verify-release-tag.sh,
# and refuses to run without Developer ID and notary credentials: every
# published release is signed and notarized. Ad-hoc is for local builds only.
#
# Signing is picked from the environment:
#
#   DEVELOPER_ID="Developer ID Application: Name (TEAMID)"
#       → hardened-runtime Developer ID signature. Without it: ad-hoc, which
#         runs fine locally but can't be published.
#
#   Notarization (needs DEVELOPER_ID too), either:
#     NOTARY_PROFILE=<name>          keychain profile from
#                                    `xcrun notarytool store-credentials`
#     NOTARY_KEY_PATH / NOTARY_KEY_ID / NOTARY_ISSUER
#                                    App Store Connect API key (CI)
#
#   KEYCHAIN=<path>                  optional keychain to sign from (CI)

set -euo pipefail

cd "$(dirname "$0")/.."

PUBLISH=0
for arg in "$@"; do
    case "$arg" in
        --publish) PUBLISH=1 ;;
        -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
        *) echo "unknown argument: $arg" >&2; exit 64 ;;
    esac
done

say()  { printf '\033[1;33m▸ %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

[[ "$(uname)" == "Darwin" ]] || die "releases build on macOS only (swift + codesign + hdiutil)"
for tool in swift lipo codesign ditto hdiutil shasum /usr/libexec/PlistBuddy; do
    command -v "$tool" >/dev/null || die "missing tool: $tool"
done

PLIST_SRC="Resources/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_SRC")"
BUILD="$(git rev-list --count HEAD)"
TAG="v${VERSION}"

# In CI the tag *is* the trigger — refuse to publish a tag that disagrees
# with the plist, or users download "v0.4" that reports itself as 0.3.
if [[ -n "${GITHUB_REF_NAME:-}" && "${GITHUB_REF_TYPE:-}" == "tag" && "$GITHUB_REF_NAME" != "$TAG" ]]; then
    die "tag $GITHUB_REF_NAME doesn't match Info.plist version $VERSION (expected $TAG)"
fi

if [[ -z "${CI:-}" && -n "$(git status --porcelain)" ]]; then
    die "working tree is dirty — commit first so the release matches a real commit"
fi

NOTARY_ARGS=()
CAN_NOTARIZE=0
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
    CAN_NOTARIZE=1
elif [[ -n "${NOTARY_KEY_PATH:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER:-}" ]]; then
    NOTARY_ARGS=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
    CAN_NOTARIZE=1
fi

# Check publish preconditions before the slow part (build + two notarizations),
# not after it.
if [[ $PUBLISH -eq 1 ]]; then
    # Every published release is signed and notarized. No fallback: v0.3 went
    # out ad-hoc because the secrets weren't set yet, and nothing stopped it.
    [[ -n "${DEVELOPER_ID:-}" ]] || die "--publish needs DEVELOPER_ID — releases are never ad-hoc"
    [[ $CAN_NOTARIZE -eq 1 ]] || die "--publish needs notary credentials (NOTARY_PROFILE or NOTARY_KEY_*) — releases are always notarized"
    command -v gh >/dev/null || die "--publish needs the GitHub CLI (brew install gh)"
    if gh release view "$TAG" >/dev/null 2>&1; then
        die "release $TAG already exists — bump CFBundleShortVersionString"
    fi
    # Only a tag signed by a hardware key (.github/allowed_signers) ships.
    # Fetch it from origin rather than trusting the local ref: that's what
    # the release will point at, and actions/checkout can strip an annotated
    # tag down to a lightweight one, signature and all.
    git fetch --quiet --force origin "refs/tags/$TAG:refs/tags/$TAG" 2>/dev/null \
        || die "no $TAG on origin — git tag -s $TAG -m 'Flash $VERSION' && git push origin $TAG"
    tools/verify-release-tag.sh "$TAG"
    # Release assets on a private repo 404 for everyone else, including brew.
    if [[ "$(gh repo view --json visibility --jq .visibility 2>/dev/null)" != "PUBLIC" ]]; then
        say "warning: repo isn't public, so only collaborators can download this release"
    fi
fi

DIST="dist"
APP="$DIST/Flash.app"
ZIP="$DIST/Flash-${VERSION}.zip"
DMG="$DIST/Flash-${VERSION}.dmg"

say "Flash $VERSION (build $BUILD)"
rm -rf "$DIST"
mkdir -p "$DIST"

# ── 1. Universal binary ─────────────────────────────────────────────────
say "building universal binary (arm64 + x86_64)"
swift build -c release --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
BINARY="$BIN_DIR/Flash"
[[ -x "$BINARY" ]] || die "binary not found at $BINARY"
lipo -info "$BINARY"
HOOK_BINARY="$BIN_DIR/FlashAgentHook"
[[ -x "$HOOK_BINARY" ]] || die "hook binary not found at $HOOK_BINARY"
lipo -info "$HOOK_BINARY"

# ── 2. Bundle ───────────────────────────────────────────────────────────
say "assembling $APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Flash"
cp "$HOOK_BINARY" "$APP/Contents/MacOS/flash-agent-hook"
cp "$PLIST_SRC" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
cp Resources/Flash.icns "$APP/Contents/Resources/Flash.icns"
# Ships inside the bundle so dmg users can point git at it — see README.
cp tools/git-ssh-keygen-flash tools/flash-notify tools/flash-askpass tools/flash-agent-hook "$APP/Contents/Resources/"
cp -R tools/git-hooks "$APP/Contents/Resources/git-hooks"

# ── 3. Sign ─────────────────────────────────────────────────────────────
# macOS ships bash 3.2, where "${empty[@]}" trips `set -u` — hence the
# ${arr[@]+"${arr[@]}"} dance wherever an array may be empty.
KEYCHAIN_ARGS=()
if [[ -n "${KEYCHAIN:-}" ]]; then KEYCHAIN_ARGS=(--keychain "$KEYCHAIN"); fi

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    say "signing with Developer ID (hardened runtime)"
    # Helper first: signing the bundle doesn't sign other executables in
    # MacOS/, and notarization rejects an unsigned one.
    for code in "$APP/Contents/MacOS/flash-agent-hook" "$APP"; do
        ENTITLEMENTS=()
        if [[ "$code" == "$APP" ]]; then ENTITLEMENTS=(--entitlements Resources/Flash.entitlements); fi
        codesign --force --timestamp --options runtime ${ENTITLEMENTS[@]+"${ENTITLEMENTS[@]}"} \
            ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$code"
    done
    SIGNED=1
else
    say "no DEVELOPER_ID — ad-hoc signing (users will need to approve first launch)"
    codesign --force --sign - "$APP/Contents/MacOS/flash-agent-hook"
    codesign --force --sign - --entitlements Resources/Flash.entitlements "$APP"
    SIGNED=0
fi
codesign --verify --strict --verbose=2 "$APP"

# ── 4. Notarize the app (optional) ──────────────────────────────────────
notarize() {  # $1 = file to submit
    say "notarizing $(basename "$1") — usually a few minutes"
    local out id status
    out="$(xcrun notarytool submit "$1" "${NOTARY_ARGS[@]}" --wait --output-format json)" || true
    id="$(printf '%s' "$out" | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p')"
    status="$(printf '%s' "$out" | sed -n 's/.*"status" *: *"\([^"]*\)".*/\1/p')"
    if [[ "$status" != "Accepted" ]]; then
        # The submit output only says "Invalid"; the log says *why*
        # (unsigned binary, missing hardened runtime, bad timestamp…).
        echo "$out" >&2
        [[ -n "$id" ]] && xcrun notarytool log "$id" "${NOTARY_ARGS[@]}" >&2
        die "notarization ${status:-failed} for $(basename "$1")"
    fi
    say "notarized ✓ ($id)"
}

staple() {  # $1 = notarized .app or .dmg
    # Stapling fetches the ticket from Apple's CDN, which drops connections
    # now and then (v0.3.1's first run died on NSURLError -1005 after both
    # notarizations had passed). The ticket is already issued; just retry.
    local try
    for try in 1 2 3 4 5; do
        xcrun stapler staple "$1" && xcrun stapler validate "$1" && return 0
        [[ $try -eq 5 ]] && break
        say "staple attempt $try failed for $(basename "$1"), retrying in $((try * 10))s"
        sleep $((try * 10))
    done
    die "couldn't staple $(basename "$1") after 5 attempts"
}

NOTARIZED=0
if [[ $SIGNED -eq 1 && $CAN_NOTARIZE -eq 1 ]]; then
    # notarytool wants an archive; staple the ticket onto the .app itself so
    # it verifies offline, then build the real artifacts from the stapled app.
    ditto -c -k --keepParent "$APP" "$DIST/notarize.zip"
    notarize "$DIST/notarize.zip"
    rm "$DIST/notarize.zip"
    staple "$APP"
    # What a user's Mac will decide on first launch: must say "Notarized Developer ID".
    spctl --assess --type execute -vv "$APP"
    NOTARIZED=1
elif [[ $SIGNED -eq 1 ]]; then
    say "no notary credentials — signed but not notarized"
fi

# ── 5. Artifacts ────────────────────────────────────────────────────────
say "zipping → $ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

say "building disk image → $DMG"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"   # drag-to-install target
hdiutil create -volname "Flash $VERSION" -srcfolder "$STAGE" \
    -ov -format UDZO "$DMG" >/dev/null

if [[ $SIGNED -eq 1 ]]; then
    codesign --force --timestamp ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} --sign "$DEVELOPER_ID" "$DMG"
fi
if [[ $NOTARIZED -eq 1 ]]; then
    notarize "$DMG"
    staple "$DMG"
fi

( cd "$DIST" && shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" > SHA256SUMS )

# ── 6. Release notes ────────────────────────────────────────────────────
NOTES="$DIST/RELEASE_NOTES.md"
PREV_TAG="$(git describe --tags --abbrev=0 "${TAG}^" 2>/dev/null || git describe --tags --abbrev=0 2>/dev/null || true)"
[[ "$PREV_TAG" == "$TAG" ]] && PREV_TAG=""
# An immutable tag can outlive a cancelled run. Include everything since
# the last published release when it belongs to this line of development.
if [[ $PUBLISH -eq 1 ]] && latest="$(gh release view --json tagName --jq .tagName)" &&
    [[ -n "$latest" && "$latest" != "$TAG" ]] && git merge-base --is-ancestor "refs/tags/$latest" HEAD; then
    PREV_TAG="refs/tags/$latest"
fi
{
    echo "## Install"
    echo
    echo "1. Download **Flash-${VERSION}.dmg**, open it, drag **Flash** into **Applications**."
    echo "2. Launch Flash — it lives in the menu bar (bolt-shield icon), no Dock icon."
    echo
    echo "Requires macOS 14+ · universal (Apple Silicon + Intel) · build $BUILD"
    echo
    echo "## Changes"
    echo
    if [[ -n "$PREV_TAG" ]]; then
        git log --no-merges --format='- %s' "${PREV_TAG}..HEAD"
    else
        git log --no-merges --format='- %s' -20
    fi
    echo
    echo "Checksums (SHA-256):"
    echo '```'
    cat "$DIST/SHA256SUMS"
    echo '```'
} > "$NOTES"

say "done:"
( cd "$DIST" && du -h -- * )
echo "   signed: $([[ $SIGNED -eq 1 ]] && echo 'Developer ID' || echo 'ad-hoc')   notarized: $([[ $NOTARIZED -eq 1 ]] && echo yes || echo no)"

# ── 7. Publish ──────────────────────────────────────────────────────────
require_notarized() {  # $1 = file, rest = spctl assessment options
    local file="$1" out
    shift
    out="$(spctl --assess -vv "$@" "$file" 2>&1)" || die "$(basename "$file") failed Gatekeeper — refusing to publish: $out"
    [[ "$out" == *"source=Notarized Developer ID"* ]] || die "$(basename "$file") isn't notarized — refusing to publish: $out"
}

if [[ $PUBLISH -eq 1 ]]; then
    # Judge what actually ships, not the flags that say how it was built.
    require_notarized "$APP" --type execute
    require_notarized "$DMG" --type open --context context:primary-signature
    say "publishing GitHub release $TAG"
    # --verify-tag: never let gh mint an unsigned tag on its own.
    gh release create "$TAG" "$DMG" "$ZIP" "$DIST/SHA256SUMS" \
        --title "Flash $VERSION" \
        --notes-file "$NOTES" \
        --verify-tag
fi
