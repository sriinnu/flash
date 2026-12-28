# Flash: developer guide

This is a menu-bar-only macOS app written in Swift, using AppKit and SwiftUI. It has **no dependencies**. Everything builds with SwiftPM plus a small Makefile.

## Quick start

```sh
make run       # build, bundle, run in the foreground; logs stream to the terminal
make install   # build + replace /Applications/Flash.app (kills the running copy)
make check-install  # signature, notarization, quarantine approval of the installed app
make icon      # Resources/logo.svg → logo.png + Flash.icns (needs: npm i --no-save playwright-core)
make release   # universal, signed dmg + zip in dist/ (see Releasing)
make selftest  # guided test of every detection path, needs Flash running
make clean
```

Requirements: macOS 14+ and Xcode 15+ (Swift 5.9). A FIDO key is needed for real tests. Test Flash and Preview work without one.

Logs go to `~/Library/Logs/Flash.log`. They're always written, including when the app is launched from Finder.

## Architecture

![Flash architecture](docs/architecture.svg)

Both diagrams in this guide are drawn with inkline: edit `docs/*.html`, then re-export the `.svg` next to it with inkline's `export_svg.py`.

**Rule of thumb for new detectors:** only something that is *blocked on the user* calls `FlashController.trigger`. Everything else (commits, pushes, stats) goes to `ActivityLog`. Firing the full-screen alert for things that don't need the user trains them to ignore it.

| File | What lives there |
|---|---|
| `FlashApp.swift` | App entry, `AppDelegate`: status item, popover, right-click menu, singleton guard, crash breadcrumbs |
| `FlashController.swift` | Alerts, prompt checks (`PromptProbe`), wake and unlock, reminders, touch stats, overlay windows |
| `FlashOverlay.swift` | `OverlayWindow`, `OverlayView` base + shared helpers, `BorderGeometry`, Classic, Comet, SuccessRipple |
| `AlertEffects.swift` | Marquee, Target lock, Heartbeat |
| `MenuPanelView.swift` | Left-click popover |
| `SettingsView.swift` | Tabbed Settings (Alerts / Detection / About), `StyleTile`, `Swatch` |
| `Settings.swift` | `FlashColor`, `AlertStyle`, `ReminderInterval`, `FlashSettings` (UserDefaults) |
| `WatchManager.swift` | Starts and stops every detection engine as one; pause state |
| `FidoSniffer.swift` | IOHID manager on usage page `0xF1D0`, CTAPHID parser |
| `SignTrigger.swift` | Deprecated signal protocol for older signing wrappers (`SIGUSR1` = touch needed, `SIGUSR2` = done, exit code in `$TMPDIR/flash-signing-result`). Both signals are ignored from launch, so they can never terminate Flash |
| `EventInbox.swift` | Inbox folder watcher + `InboxRouter` (`prompt.begin/end`, `attrib`) |
| `AuthPromptWatcher.swift` | Polls on-screen window owners (`SecurityAgent`, `coreautha`, `pinentry-mac`); on "dialog up" logs the asker, the window geometry, and the time it stayed up |
| `ProcessSnapshot.swift` | The process table via libproc and `KERN_PROCARGS2` (path, working directory, args, a few env keys) for keychain attribution |
| `RepoActivityWatcher.swift` | FSEvents on watched roots; parses reflogs (`commit…`, `update by push`) |
| `ActivityLog.swift` | `ActivityEvent`, `Actor`, the in-memory log shown in the panel |
| `SSHPromptRouting.swift` | `launchctl setenv SSH_ASKPASS…` toggle |
| `Log.swift` | stdout + `~/Library/Logs/Flash.log` (redacted, 0600) |
| `LogTail.swift` | `LogTail` (follows Flash.log like `tail -F`, reopening after a prune) and `LogViewer`, the model behind the Logs window (its `scope` is set by the picker or a `flash://logs?view=audit` / `?tag=` URL) |
| `tools/git-ssh-keygen-flash` | `gpg.ssh.program` wrapper, shipped in `Contents/Resources`: `prompt.begin kind=touch` with a per-run id and its pid, then `prompt.end` by exit code (Ctrl-C = `ok=0`) |
| `tools/flash-notify` | The one client for the inbox; works out agent vs you from the process tree |
| `AgentHooks.swift` | `AgentHookRouter`: Claude Code hook JSON → agent-waiting alert, secret-access notice ("printed …" from the hook's verdict), log |
| `FlashCore/` | Shared by the app and the hook binary, no AppKit. `Redact` (secret shapes → `[REDACTED kind]`), `ToolCall` (per-tool targets, named secret rules, keychain item, summary cut around the match), `DataMask` (blanks text that's only written, so rules see what runs), `AgentIdentity` (model from the transcript, provider from Claude Code's env), `GitRepo` (name, branch, remotes from `.git`, worktree-aware), `KeychainAttribution` (which client process is blocked on a dialog, and who started it), `LogScope` (all / audit / one tag), `HookPayload` (what's forwarded; drops `tool_response` for an `OutputVerdict`), `PromptLedger` (what's waiting and when to check it), `ProcessIdentity` (pid plus start time, so a reused pid isn't the same process), `AlertKind`. Tests: `make test` |
| `FlashAgentHook/main.swift` | The hook binary, `Contents/MacOS/flash-agent-hook`: stdin JSON → filter → sanitize → 0600 `.hook` file in the inbox; adds `flash_agent` (model, provider) |
| `ActivityView.swift` | The Flash Activity window: 7 days, grouped by day |
| `LogsView.swift` | The Flash Logs window: live Flash.log, scope picker (all, Audit, one engine), text filter, Follow (paused by scrolling back on macOS 15+), Copy |
| `tools/flash-agent-hook` | Shim at the path settings.json uses (`Contents/Resources`); execs the hook binary, or `.build/*/FlashAgentHook` from a checkout |
| `tools/flash-askpass` | `core.askPass` / `SSH_ASKPASS`: flashes, then asks through a dialog |
| `tools/git-hooks/` | Optional global hooks: forward to the repo's own hooks, then report who made the change |
| `Resources/logo.svg` | Icon master. The screen tile, two comets colliding at the bottom, a bolt striking the collision point. `logo.png` and `Flash.icns` are rendered from it |
| `tools/render-logo.mjs` | SVG → PNG + `.icns` through headless Chrome (every size rendered from the vector) |
| `tools/setup-release-secrets.sh` | `make release-secrets`: uploads all release secrets via `gh` |
| `tools/update-cask.sh` + `packaging/homebrew/` | Homebrew cask template → `sriinnu/homebrew-tap` |
| `tools/release.sh` | Release pipeline (build → sign → notarize → dmg/zip → GitHub) |
| `tools/flash-selftest` | `make selftest`: triggers each detection path for real, records pass/fail |
| `docs/*.html` → `docs/*.svg` | Diagram sources (inkline) and the SVGs this guide embeds. They follow the reader's light/dark theme |

### Detection notes

- **FidoSniffer** opens keys non-exclusively and watches for `KEEPALIVE` with status `UP_NEEDED`. A response packet means the key was touched; `ERROR` means it was cancelled. Some HID stacks prepend a report-ID byte, so the parser checks offset 0 and then offset 1.
- **SSH signing:** libfido2 *seizes* the device (`kIOHIDOptionsTypeSeizeDevice`) during a signature, which evicts the sniffer. That's why signing is reported by the wrapper itself, through `flash-notify`. The helper PID keeps the alert alive. Each invocation gets its own ID and reports success only on exit code zero. In `flash-askpass` notification mode, SSH ends a touch notice with TERM without reporting a signing result. INT and HUP cancel it. Run `swift test --filter SigningHelperTests` to exercise the scripts with a private test inbox.
- **Prompt checks** keep the light honest both ways. Every waiting prompt is checked 45s after it starts (agents: 10 min), then once per interval. If its engine can say it's still up, it stays on: the dialog watcher checks the owner is still on screen, the sniffer checks keepalives are still arriving, and an inbox prompt with a `pid` checks that process is still running. If the engine can't say, or says it's gone, the prompt is cleared so its id can alert again; without that, a crashed helper would leave its id "active" forever and swallow every later alert. The state lives in `FlashCore.PromptLedger`, tested with an explicit clock.
- **Wake and unlock.** On wake the overdue checks run at once. When the screens wake or the screen unlocks, whatever is still waiting pulses again and the rail is redrawn; never under the lock screen, where the overlay can't draw.

### Event inbox protocol

`flash-notify key=value …` writes one file into `~/Library/Application Support/Flash/inbox/` containing `ts`, `actor`, `agent` and `app` fields, followed by the caller's fields. Files older than 30s are dropped unread.

| `event=` | Fields | Effect |
|---|---|---|
| `prompt.begin` | `id`, `kind` (`touch`, `ssh-passphrase`, `pin`, `password`, `username`, `confirm`), optional `pid` | Alert + log entry. With `pid` (a process that lives as long as the prompt, like `flash-askpass`), the light stays on until that process ends; a pid that's already gone means nothing is waiting |
| `prompt.end` | `id`, `ok` (`1`/`0`) | Resolve; green ripple only on `ok=1` |
| `attrib` | `sha` | Sets who made that commit/push in the activity log |

Debug a prompt that doesn't alert: `FLASH_DEBUG_WINDOWS=1 make run` logs every window owner that appears on screen.

### Alert kinds

`AlertKind` decides the look: `.auth` (keys, passwords; the original `alertStyle`/`flashColor` keys), `.agentWaiting` (Heartbeat, ultraviolet) and `.secretAccess` (Target lock, crimson, via `FlashController.notice`: one alert, no trigger state, no reminders). Agent waits are checked after 10 minutes instead of 45 s; the hook can't yet say whether the session is still waiting, so they are cleared then. Approving an agent isn't a key touch, so it neither counts nor ripples.

Claude Code doesn't say whether a call was auto-approved. `AgentHookRouter` treats a `PostToolUse` that had a `PermissionRequest` (same session, same tool input) as yours, and one without as auto-approved. The hook script checks `Application Support/Flash/agent-waiting/<session>` so ordinary tool calls never reach the inbox; keep its `secrets` regex at least as wide as `ToolCall.secretPattern`.

## Adding an alert style

1. Subclass `OverlayView` and override `play(completion:)`. Build layers with `strokeLayer`, `glow`, `keyframes(_:_:over:eased:)` and `group`. Keep geometry on `BorderGeometry` (`loop`, `half`, `quarter`, `perimeter`, `gradientRail`).
2. Wrap every animation in `runTransaction { … }` so `completion` fires when the whole effect finishes. That's what orders the window out.
3. Leave model values invisible (opacity 0, `strokeEnd` 0), so nothing lingers between the last frame and `orderOut`.
4. Add the case to `AlertStyle` (label + blurb), a symbol and short label in `SettingsView.swift`, and a branch in `FlashController.pulseAll`.
5. Give it a *different motion* from the existing ones (travel, flow, snap, rhythm). A new style that only differs in colour isn't worth a setting.

Reduce Motion and reminder escalation force Classic automatically. Nothing to do per style.

## Releasing

Test the signed candidate before tagging. With two simultaneous prompts, switch from Apple Terminal to Ghostty and back. Leave a Terminal utility window open during the test. Flash must skip windows without tabs, find a single matching device and confirm the selected tab. Run `make test` to exercise the search with missing windows, unavailable tabs and duplicate devices without requesting Automation permission.

If publication stops after a tag was pushed, verify that GitHub has no release for that tag. Keep the tag intact. A code fix needs a new signed version. The published changelog starts at the last GitHub release on this branch so an unpublished tag cannot hide changes.

Version lives in **one place**: `CFBundleShortVersionString` in `Resources/Info.plist`. The build number is `git rev-list --count HEAD`.

```sh
# From the verified merge of the version PR on a clean main checkout
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
git tag -s "v$version" -m "Flash $version"
git verify-tag "v$version"
git push origin "refs/tags/v$version"
tools/verify-release-tag.sh "v$version"
gh workflow run release.yml --ref "v$version" -f tag="v$version" -f publish=true
```

![Flash release pipeline](docs/release-pipeline.svg)

**Only a hardware-signed tag ships.** `release.sh --publish` fetches the tag from origin, checks it points at HEAD, and runs `git verify-tag` against `.github/allowed_signers` (the Titan and Secure Enclave keys, no software keys). It then publishes with `gh release create --verify-tag`, so `gh` never mints an unsigned tag of its own. CI also refuses a tag that doesn't match the plist.

**Provenance.** CI attests the dmg and zip with `actions/attest-build-provenance`. Anyone can check a download came from this workflow: `gh attestation verify Flash-<v>.dmg --repo sriinnu/flash`.

Running the workflow manually (*Actions → Release → Run workflow*) is a dry run: it builds and uploads artifacts but doesn't publish or attest.

| Where | Signing | Notarization |
|---|---|---|
| Local | `DEVELOPER_ID="Developer ID Application: Name (TEAMID)"` | `NOTARY_PROFILE=<name>` from `xcrun notarytool store-credentials` |
| GitHub `release` environment | `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `DEVELOPER_ID` | `NOTARY_KEY_P8_BASE64`, `NOTARY_KEY_ID`, `NOTARY_ISSUER` |

**Set them all at once:** `make release-secrets`. It finds the Developer ID identity in your keychain and reads the rest from the Apple dev vault in iCloud Drive (`apple-dev-account/`: the shared `developer-id.p12` and its password, plus `flash/AuthKey_*.p8`, `key_id.md`, `issuer.md`). Without the vault, it falls back to the newest `.p12`/`.p8` in Downloads, Desktop or Documents. It checks that the `.p12` password is right, offers to create the tap repo, and uploads everything with `gh secret set --env release`, so nothing is echoed or written to disk. The certificate and API key are per Apple team, so ones from other apps work unchanged.

Without the signing and notary secrets, `release.sh --publish` refuses to run and the release job fails, so nothing ships unsigned. Ad-hoc is for local builds and manual dry runs only.

The secrets live on the **`release` environment**, not the repo. Only `main` and `v*` tags can deploy to it, so a workflow run from any other branch can't read the signing certificate. The workflow's actions are pinned to commit SHAs for the same reason, and Dependabot keeps the pins current.

**Notarization** fails loudly. On a rejection, `release.sh` prints Apple's log with the exact reasons. On success it staples, runs `stapler validate`, and runs `spctl --assess`, which should say "Notarized Developer ID".

**Homebrew.** Once Sriinnu approves the deployment and the release publishes, run `make publish-cask` on your own `gh` login. The script downloads the DMG anonymously, checks it against `SHA256SUMS`, verifies its provenance and notarization, then opens a PR on `sriinnu/homebrew-tap`. It checks the signed commit and the rendered cask, requires the PR to change only `Casks/flash.rb`, and verifies the squash merge. If the head moves, inspect the PR before retrying. Branch cleanup follows the tap's GitHub settings.

**Installed app.** After upgrading the cask, open `/Applications/Flash.app` and run `make check-install`. Check the running version in About. To test navigation, trigger waits in two sessions in the same directory, select each in Flash, and compare the selected tab's `tty` with its label. Repeat with a Ghostty split and Apple Terminal. Close a waiting tab and confirm that Flash refuses to select another one. The first jump in each app can prompt for Automation access.

**Tags and releases are immutable.** A ruleset blocks moving or deleting `v*` tags, and the repo has immutable releases on, so assets can't be swapped after publishing. A bad release gets a new version, never a re-upload.

## Gotchas

- **Finder caches app icons.** After `make icon`, reinstall and `killall Finder`.
- **The singleton guard exits a second instance at launch.** If `make run` seems to quit instantly, a launch-at-login copy is already running: `pkill -x Flash`.
- **TCC grants bind to the code signature.** Expect one re-grant when switching between ad-hoc and Developer ID builds.
- **Settings has a fixed size.** `SettingsView.windowSize` is 460 × min(560, screen − 80). Content goes into the Alerts / Detection / About tabs, each of which scrolls. Don't go back to sizing the window from SwiftUI's measured height: it overflowed laptop screens.
- **Accessory apps aren't active by default.** The popover calls `NSApp.activate` first, or ⌘-shortcuts and click-outside-to-close misbehave.
- **A dev run takes over ssh prompts.** With *SSH prompts via Flash* on, `make run` points the global `launchctl SSH_ASKPASS` at the checkout's `Flash.app`. Relaunching the installed app points it back; check with `launchctl getenv SSH_ASKPASS`.
- **macOS ships bash 3.2.** Scripts avoid bash 4 features and guard empty array expansions under `set -u`.

## Roadmap

See `TODO.md`: GUI password-dialog watcher (AX), terminal prompt watcher, per-trigger colours, display picker.
