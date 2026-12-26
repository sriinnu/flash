#!/usr/bin/env bash
#
# update-cask.sh — render the Homebrew cask for the current release and
# publish it to the tap.
#
#   tools/update-cask.sh --print            # just show the cask
#   tools/update-cask.sh                    # check the release, PR it into $TAP_REPO, merge
#
# Run by hand after a release, on your own gh login: CI holds no tap token, the
# same way kosha holds no npm token and waits for `npm stage approve`. Version
# comes from Resources/Info.plist, the sha256 from the release's own SHA256SUMS,
# never a local build. The published dmg must be attested and notarized before
# the tap moves. The tap's main needs PRs and signed
# commits, and it's shared with the other apps, so this goes the same way
# their bumps do: branch flash-<version> → commit via GraphQL
# createCommitOnBranch (GitHub signs it) → PR "flash <version>" → squash
# merge (GitHub signs that too). Safe to re-run: it reuses the branch/PR and stops if already current.
#
#   TAP_REPO   default sriinnu/homebrew-tap   → brew install --cask sriinnu/tap/flash

set -euo pipefail
cd "$(dirname "$0")/.."

die() { printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2; exit 1; }
say() { printf '\033[1;33m▸ %s\033[0m\n' "$*"; }

TAP_REPO="${TAP_REPO:-sriinnu/homebrew-tap}"
CASK_PATH="Casks/flash.rb"
TEMPLATE="packaging/homebrew/flash.rb.template"

# macOS only: the notarization check below needs spctl.
[[ "$(uname)" == "Darwin" ]] || die "update-cask.sh runs on macOS only (it checks notarization with spctl)"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
[[ -n "$VERSION" ]] || die "couldn't read CFBundleShortVersionString"
DMG="Flash-${VERSION}.dmg"

RELEASE_URL="https://github.com/sriinnu/flash/releases/download/v$VERSION"
sums="$(curl -fsSL --retry 3 "$RELEASE_URL/SHA256SUMS")" \
    || die "can't read SHA256SUMS from the v$VERSION release. Is it published?"
SHA256="$(printf '%s\n' "$sums" | awk -v f="$DMG" '$2 == f { print $1 }')"
[[ ${#SHA256} -eq 64 ]] || die "no sha256 for $DMG in the release's SHA256SUMS"

cask="$(sed -e "s/{{VERSION}}/$VERSION/" -e "s/{{SHA256}}/$SHA256/" "$TEMPLATE")"

if [[ "${1:-}" == "--print" ]]; then
    printf '%s\n' "$cask"
    exit 0
fi

command -v gh >/dev/null || die "needs the GitHub CLI (gh)"

# Fetch the dmg the way `brew install` will: anonymously. A private source
# repo (or a missing asset) 404s here, and a cask pointing at it would break
# every install. The checksum must match too, or brew refuses it.
url="$(printf '%s\n' "$cask" | sed -n 's/^ *url "\(.*\)"$/\1/p' | sed "s/#{version}/$VERSION/g")"
[[ "$url" == https://* ]] || die "couldn't read the url from $TEMPLATE"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
tmp="$tmpdir/$DMG"
curl -fsSL --retry 3 -o "$tmp" "$url" \
    || die "can't download $url anonymously. Is the repo public and the release published?"
got="$(shasum -a 256 "$tmp" | awk '{ print $1 }')"
[[ "$got" == "$SHA256" ]] || die "downloaded dmg sha256 $got ≠ SHA256SUMS $SHA256"

# The tap's approval step: judge what users will download, not how it was built.
gh attestation verify "$tmp" --repo sriinnu/flash >/dev/null \
    || die "$DMG has no valid attestation from sriinnu/flash"
assessment="$(spctl --assess -vv --type open --context context:primary-signature "$tmp" 2>&1)" \
    || die "$DMG failed Gatekeeper: $assessment"
[[ "$assessment" == *"source=Notarized Developer ID"* ]] || die "$DMG isn't notarized: $assessment"

BRANCH="flash-$VERSION"
TITLE="flash $VERSION"
b64() { printf '%s\n' "$cask" | base64 | tr -d '\n'; }

# Already current on main (a re-run after a successful merge)? Nothing to do.
main_b64="$(gh api "repos/$TAP_REPO/contents/$CASK_PATH" --jq .content 2>/dev/null | tr -d '\n' || true)"
if [[ "$main_b64" == "$(b64)" ]]; then
    echo "$TAP_REPO already has flash $VERSION"
    exit 0
fi

# Branch off main, unless a previous run already made it.
if ! gh api "repos/$TAP_REPO/git/ref/heads/$BRANCH" >/dev/null 2>&1; then
    base="$(gh api "repos/$TAP_REPO/git/ref/heads/main" --jq .object.sha)"
    gh api -X POST "repos/$TAP_REPO/git/refs" -f ref="refs/heads/$BRANCH" -f sha="$base" >/dev/null
    say "branch $BRANCH"
fi

# Commit with GraphQL createCommitOnBranch, not the REST contents API: with a
# user token, REST commits come out unsigned, and the tap requires signed
# commits, so the PR could never merge. createCommitOnBranch commits are
# signed by GitHub.
branch_b64="$(gh api "repos/$TAP_REPO/contents/$CASK_PATH?ref=$BRANCH" --jq .content 2>/dev/null | tr -d '\n' || true)"
if [[ "$branch_b64" != "$(b64)" ]]; then
    command -v jq >/dev/null || die "needs jq"
    head="$(gh api "repos/$TAP_REPO/git/ref/heads/$BRANCH" --jq .object.sha)"
    jq -n --arg repo "$TAP_REPO" --arg br "$BRANCH" --arg head "$head" \
          --arg msg "$TITLE" --arg path "$CASK_PATH" --arg c "$(b64)" '{
        query: "mutation($i: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $i) { commit { oid } } }",
        variables: { i: {
            branch: { repositoryNameWithOwner: $repo, branchName: $br },
            expectedHeadOid: $head,
            message: { headline: $msg },
            fileChanges: { additions: [ { path: $path, contents: $c } ] } } } }' \
        | gh api graphql --input - --jq '.data.createCommitOnBranch.commit.oid' >/dev/null
    say "committed $CASK_PATH on $BRANCH (signed by GitHub)"
fi

# A retry may find a branch that changed after the previous run.
verify_cask() {
    local sha="$1" contents
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "missing commit for $TAP_REPO"
    [[ "$(gh api "repos/$TAP_REPO/commits/$sha" --jq '.commit.verification.verified')" == true ]] \
        || die "unverified tap commit $sha"
    contents="$(gh api "repos/$TAP_REPO/contents/$CASK_PATH?ref=$sha" --jq .content | tr -d '\n')"
    [[ "$contents" == "$(b64)" ]] || die "unexpected $CASK_PATH at $sha"
}
head="$(gh api "repos/$TAP_REPO/git/ref/heads/$BRANCH" --jq .object.sha)"
verify_cask "$head"

# Open the PR (or find the one a previous run opened), then squash only the verified head.
pr="$(gh api "repos/$TAP_REPO/pulls?head=${TAP_REPO%%/*}:$BRANCH&base=main&state=open" --jq '.[0].number // empty')"
if [[ -z "$pr" ]]; then
    pr="$(gh api -X POST "repos/$TAP_REPO/pulls" \
        -f title="$TITLE" -f head="$BRANCH" -f base=main \
        -f body="Bump cask to $VERSION (sha256 $SHA256). Opened by tools/update-cask.sh." \
        --jq .number)"
fi
say "PR #$pr"
files="$(gh api "repos/$TAP_REPO/pulls/$pr/files" --jq '.[] | .filename, (.previous_filename // empty)')"
[[ "$files" == "$CASK_PATH" ]] || die "unexpected files in $TAP_REPO#$pr"
merged="$(gh api -X PUT "repos/$TAP_REPO/pulls/$pr/merge" -f merge_method=squash -f sha="$head" \
    --jq 'select(.merged) | .sha')" || die "couldn't merge $TAP_REPO#$pr — check the PR and retry"
verify_cask "$merged"
echo "published flash $VERSION to $TAP_REPO (#$pr)"
