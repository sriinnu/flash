<p align="center">
  <img src="Resources/logo.png" width="140" alt="Flash logo">
</p>

<h1 align="center">Flash</h1>

<p align="center">A macOS menu-bar app that lights up your screen edges when something is waiting on you:<br>a security key touch, a keychain prompt, or an agent's <code>git push</code> stuck on a passphrase.</p>

<p align="center">
  <a href="https://github.com/sriinnu/flash/releases/latest"><img src="https://img.shields.io/github/v/release/sriinnu/flash?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/sriinnu/flash" alt="MIT license"></a>
</p>

<p align="center">Apple Silicon & Intel · no dependencies · signed and notarized</p>

---

Security keys blink a tiny LED when they want a touch. If you're looking at another window, you miss it, and the signature times out. Flash makes that moment impossible to miss. It works with YubiKey, Google Titan, and any FIDO2/U2F key, and it also catches coding agents (Claude Code, Codex, Cursor) whose `git commit` or `git push` is quietly waiting on your key or passphrase.

## What it catches

| Waiting on you | How |
|---|---|
| FIDO / passkey touch (browser, WebAuthn) | Watches USB security-key traffic |
| SSH commit signing with an `sk-` key | `git-ssh-keygen-flash` wrapper |
| Keychain, password, Touch ID, GPG PIN dialogs | Watches for those system dialogs on screen, and logs who asked: the command-line tool blocked on it (`security`, a git credential helper, `codesign`, `ssh-add`, …) and the agent or terminal that started it |
| git/ssh passphrase, PIN, credential, key touch | `flash-askpass` |
| Claude Code waiting for your approval | `flash-agent-hook` (Claude Code hooks) |

Each kind has its own look, so you know what happened before reading anything: your key in your chosen style (Comet, amber by default), an **agent waiting** as an ultraviolet heartbeat, and an **agent reading a secret** you weren't asked about (keychain, 1Password, `~/.ssh`, `.env`) as a crimson target lock that plays once. Change them in **Settings → Alerts → Per event**.

It also keeps an **activity log** of commits, pushes, prompts and agent requests, with agent vs you, for 7 days. The panel shows the latest; **All** opens the week. The log never flashes.

## Find a waiting prompt

When an agent needs approval, look for the **purple hand** in the Mac menu bar. Hover over it to see the waiting app when Flash can identify it. Click once to go to a single prompt. If several prompts are waiting, pick one from the menu. **Shift-click** always opens the menu. **Option-click** opens Logs.

For local agents in Ghostty or Apple Terminal, Flash uses the terminal device (for example, `ttys003`) to find the exact tab, including the pane in a Ghostty split. Two tabs can share a project and command. If the original session closes or the match is ambiguous, Flash won't guess.

The first time you select a prompt in each terminal app, macOS may ask whether Flash can control that app. Choose **Allow** to enable the jump. If you declined, open **System Settings → Privacy & Security → Automation**, expand **Flash**, enable the terminal you use, then click the waiting prompt again. If Flash isn't listed, select a live terminal prompt first. You can run `tty` in the tab to compare its device with the one in Flash.

Other editors support app focus only. Flash doesn't select individual tmux panes or remote sessions. A security key alone may not identify the requester. Flash leaves those entries in the menu without a jump action. Focusing a prompt never answers it.

In recent activity or **All**, use the copy icon on an agent row. For Bash commands received during this session, Flash copies the command on this Mac with recognized secrets masked, including lines cut off in the preview. After a restart or when the agent supplied only a description, the action is **Copy Summary**. A request for approval does not prove a command ran. Review copied text before sharing or running it.

## Install

```sh
brew install --cask sriinnu/tap/flash
```

Or download `Flash-x.y.dmg` from [Releases](https://github.com/sriinnu/flash/releases) and drag it to Applications. Releases are signed and notarized by Apple.

Uninstall with `brew uninstall --cask flash` (add `--zap` to remove settings and logs too).

## Git setup (optional, pick what you need)

```sh
R=/Applications/Flash.app/Contents/Resources

# Alert on SSH commit signing with a security key
git config --global gpg.format ssh
git config --global commit.gpgsign true
git config --global user.signingkey ~/.ssh/id_ed25519_sk.pub
git config --global gpg.ssh.program "$R/git-ssh-keygen-flash"

# HTTPS credential prompts → dialog + alert
git config --global core.askPass "$R/flash-askpass"

# Activity log: record who made each commit/push (agent vs you)
git config --global core.hooksPath "$R/git-hooks"
```

- With the bundled signing wrapper, each security-key signature has its own alert. A successful signature counts as a touch. A failed or cancelled signature clears only its own alert. If two signatures share one alert, check `git config --show-origin --get gpg.ssh.program`. Older wrappers that signal Flash share one result. Keep any custom signing or push policy in place when updating a wrapper.
- **ssh prompts** (passphrase, PIN, key touch): turn on **Settings → Detection → SSH prompts via Flash**. This also reaches agents in GUI apps like Claude.app. Relaunch those apps afterwards.
- **Global hooks** run each repo's own hooks first, unchanged. Repos with their own `core.hooksPath` (husky, lefthook) keep it. Undo with `git config --global --unset core.hooksPath`.
- **Apple's `ssh-keygen` lacks FIDO support?** Run `brew install openssh` and set `FLASH_SSH_KEYGEN=/opt/homebrew/bin/ssh-keygen`.

## Agent alerts (Claude Code, optional)

Add this to `~/.claude/settings.json` (merge into an existing `"hooks"` block):

```json
{
  "hooks": {
    "Notification":       [{ "hooks": [{ "type": "command", "command": "/Applications/Flash.app/Contents/Resources/flash-agent-hook", "async": true, "timeout": 5 }] }],
    "PermissionRequest":  [{ "hooks": [{ "type": "command", "command": "/Applications/Flash.app/Contents/Resources/flash-agent-hook", "async": true, "timeout": 5 }] }],
    "PostToolUse":        [{ "hooks": [{ "type": "command", "command": "/Applications/Flash.app/Contents/Resources/flash-agent-hook", "async": true, "timeout": 5 }] }],
    "PostToolUseFailure": [{ "hooks": [{ "type": "command", "command": "/Applications/Flash.app/Contents/Resources/flash-agent-hook", "async": true, "timeout": 5 }] }],
    "Stop":               [{ "hooks": [{ "type": "command", "command": "/Applications/Flash.app/Contents/Resources/flash-agent-hook", "async": true, "timeout": 5 }] }]
  }
}
```

- **Watch-only.** The hook runs async and prints nothing, so it can't approve, deny or slow down anything. It forwards approval prompts, and tool calls only when they touch or print a secret; ordinary calls stop in the hook.
- **Secrets stay out of Flash.** The hook judges a tool's output (did it print a token, or a keychain value from `security … -w`?) and drops it before anything is written. Commands and messages are redacted (`[REDACTED github-token]`) before they reach the inbox, `Flash.log` or the activity log, and those files are private to you.
- **What you see:** the activity log says what the agent asked for (*Run `git push origin main`* in *flash*). A secret read that went through a prompt is logged as *you approved* and doesn't flash; one that didn't is *auto-approved* and does. One that **printed** the secret (*· printed keychain value*, *· printed github-token*) always flashes: the value is in the agent's transcript now.
- **Who, what, why:** each entry names the rule and the item (*keychain ANTHROPIC_API_KEY*, *credentials-file*, *env-secret*), the session (`Claude 63e4ba9a`, or `Claude · Explore` for a subagent), and Flash.log keeps the exact fragment that matched. Matching looks only at what a call runs or opens: a Bash command, a file path, never an agent's prompt text or the content an Edit writes.
- **Which model, which provider:** Claude's lines name the model and where it ran: *Claude · Opus 5.5 · Anthropic API* (or Bedrock, Vertex, Foundry, *proxy host*). A subagent's call names the subagent's own model. The model is read from Claude Code's transcript, whose format isn't a promise, so a missing one is logged as *model unknown*, never guessed.
- **Writing about a secret isn't reading one:** text that's only written (a file's new content, a commit message, a PR body, a heredoc fed to `cat >`, comments) is skipped by the rules; the same command run through `$`, `tools.Bash` or a shell still counts.
- **Keychain dialogs, attributed:** when a keychain prompt appears, Flash reads the process table (libproc, no extra permissions) and logs *asked by `security find-generic-password -s X -w` ← zsh ← claude*, plus the project and branch it ran in, the provider for Claude, and how long the dialog stayed up. For a git credential prompt it names the host and the git command: *for github.com during git push origin main · in flash (main)*. A GUI app asking for its own item has no command-line asker; Flash says so rather than guess, and says when several tools could be the asker.
- Off switch: **Settings → Detection → Agent alerts**.

## Use

| | |
|---|---|
| Left-click icon | Focus a single known prompt or open the menu |
| Shift-click icon | Always open the menu, including recent activity and tests |
| Right-click icon | Plain menu |
| Settings (⌘,) | **Alerts** (style, 13 colours, reminders) · **Detection** (prompts, ssh, activity folders) · **About** |
| Logs | `~/Library/Logs/Flash.log`, also live in the app: **⌥-click** the menu-bar shield, or `open flash://logs`. The **Audit** view (`open "flash://logs?view=audit"`) shows only secret access, keychain dialogs, the hook inbox and ssh; `?tag=agent` picks one engine. Scrolling back pauses Follow (macOS 15+) |

## Build

```sh
make run       # build + run in the foreground, logs to the terminal
make install   # → /Applications/Flash.app
make test      # redaction and hook-payload tests (FlashCore)
make selftest  # with Flash running: triggers every detection path, pass/fail per step
```

Architecture, adding alert styles and releasing are covered in [DEVELOPMENT.md](DEVELOPMENT.md).
