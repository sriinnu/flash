---
name: flash
description: Work on Flash, a macOS menu-bar app (Swift/AppKit/SwiftUI, no deps) that animates the screen edges when something is blocked on the user, such as a FIDO security-key touch, a keychain or Touch ID dialog, or a git/ssh passphrase prompt. Use when changing alert effects, detection (FIDO sniffer, SSH-signing wrapper, auth-dialog watcher, askpass/inbox), the menu-bar panel or settings, or when building, releasing (notarization, Homebrew cask), or helping someone set Flash up with git.
---

# Flash

The full developer guide is in `DEVELOPMENT.md`. The user-facing setup is in `README.md`. This file covers the working rules for an agent.

## Orient first

- `Sources/Flash/` is one SwiftPM executable target, macOS 14+, Swift 5.9 tools.
- **Flow:** detection (`FidoSniffer`, `InboxRouter`, legacy `SignTrigger`) calls `FlashController.trigger` / `resolve`. The controller creates one `OverlayWindow` per screen, and each window hosts an `OverlayView` effect.
- All effects draw on `BorderGeometry`. Shared layer and keyframe helpers live on `OverlayView` in `FlashOverlay.swift`.
- UserDefaults keys: `alertStyle`, `flashColor`, `flashCount`, `reminderInterval`, `successRipple`, `watchingEnabled`, `statsDay`, `statsTouches`.

## Build and verify

- It only builds on macOS: `make run` builds, bundles and runs in the foreground. On Linux there's no AppKit or `codesign`, so say plainly that the change is **uncompiled** and give the user the exact commands to verify it.
- Detection changes: `make selftest` (or `make selftest STEP=N`) with Flash running. It triggers each path for real and asks the user what they saw.
- Manual check after UI or effect changes: menu-bar panel → **Test flash** with each style, **Test success**, Settings → **Preview**, then Classic with Reduce Motion on.
- Scripts: `bash -n` + `shellcheck` on `tools/*.sh` and `tools/git-ssh-keygen-flash`. They have to stay bash 3.2 compatible.

## Conventions

- No third-party dependencies. Main-actor work goes through `FlashController` (`@MainActor`). From AppKit or SwiftUI callbacks, hop with `Task { @MainActor in … }`, the same way the existing code does.
- Comments explain *why*, in the owner's voice. Where a person would be named, the name is "Sriinnu".
- New alert styles need a distinct *motion*, not just a new colour (see DEVELOPMENT.md → Adding an alert style).
- Colour presets pair two *different* hues; two shades of one hue read as flat. Keep the original raw values (`amber`, `cyan`, `magenta`, `lime`) stable, since they're saved settings.
- Settings keeps its fixed-size tabs (`SettingsView.windowSize`). New settings go into a tab, not a longer page.
- Keep model layer values invisible after an animation. Wrap effects in `runTransaction` so the window orders out on completion.
- Version comes only from `Resources/Info.plist` → `CFBundleShortVersionString`. Tags are `v<version>`.
- Commits: no `Co-Authored-By` or other AI-attribution trailers.

## Detection rule

Only things **blocked on the user** may call `FlashController.trigger`. Commits, pushes and stats go to `ActivityLog`, never to the alert. New inputs from outside the app go through `flash-notify` → `EventInbox` → `InboxRouter`; don't add new signal or socket channels.

## Helping a user set up git

Point `gpg.ssh.program` at `/Applications/Flash.app/Contents/Resources/git-ssh-keygen-flash` (full steps are in README → Set up git).

- By default the wrapper reports only `-Y sign` with an `sk-` key. Verification passes through. Flash must be running with watching on to display the alert.
- If Apple's `ssh-keygen` rejects the key type, set `FLASH_SSH_KEYGEN=/opt/homebrew/bin/ssh-keygen`.
- **Prompts:** `git config --global core.askPass …/flash-askpass`, plus the Settings toggle "SSH prompts via Flash" for ssh.
- **Attribution:** `git config --global core.hooksPath …/git-hooks` (optional; forwards to repo hooks).
- The bundled signing wrapper sends `prompt.begin kind=touch` with its PID and a unique request ID through `flash-notify`. It closes that ID with `prompt.end ok=1` on success or `ok=0` on failure or cancellation. The older `SIGUSR1` and `SIGUSR2` path remains in `SignTrigger.swift` for existing wrappers. Run `swift test --filter SigningHelperTests` for both paths.

## Icon

`Resources/logo.svg` is the source of truth; edit it, then `make icon` to re-render `logo.png` and `Flash.icns` (commit all three). The icon depicts the product: the tile is the screen, the comets collide at the bottom, and the bolt strikes that point. Keep that story if you change it.

## Releasing

To release: bump the plist through a PR, `git tag -s vX.Y -m "Flash X.Y" && git push origin vX.Y`, then `gh workflow run release.yml --ref vX.Y -f tag=vX.Y -f publish=true`, approve the `release` deployment, and run `make publish-cask` once the release looks right. A tag has to be signed by a key in `.github/allowed_signers` on `main` and sit on `main`; `tools/verify-release-tag.sh` enforces that.

- **The cask only works while `sriinnu/flash` is public.** Release assets on a private repo 404 for anyone without access, brew included. `update-cask.sh` downloads the dmg anonymously and checks its sha256 before touching the tap, so a private repo fails that step instead of shipping a broken cask. Don't work around the check.
- `release.sh --publish` checks its preconditions (release doesn't exist, HEAD is pushed) *before* building, because notarization takes minutes.
- A first-time user sees the Gatekeeper result, not the build log. If you touch signing, confirm `spctl --assess` still says "Notarized Developer ID".
- Release secrets are on the `release` environment (main + `v*` tags only), never repo-level. Keep workflow actions pinned to SHAs.
- The tap's `main` needs PRs. `update-cask.sh` goes branch `flash-<ver>` → PR → squash, like the other apps' bumps. Never push to the tap directly.
- `v*` tags and published releases are immutable. Fix a bad release with a new version.
- Changing the bundle id, support folder or log path means changing the cask's `uninstall`/`zap` in `packaging/homebrew/flash.rb.template` too.
