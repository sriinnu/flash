# Flash — TODO

Border-flash alerter for auth prompts. Menu-bar resident macOS app (Swift/AppKit, no deps).
When anything asks for a secret — Titan touch, password dialog, terminal prompt — the screen
edges pulse 3–4 times and stop. One sequence per prompt, then it rearms.

**Build/run:** `make install` → `/Applications/Flash.app` · `make run` for terminal debugging
**Logs:** `~/Library/Logs/Flash.log`
**Icon:** `make icon` (renders `Resources/logo.svg` → `logo.png` + `Flash.icns`)

---

## ✅ Built & verified

- [x] **Border overlay** — borderless click-through window per display, two-tone neon gradient
      stroke + glow, keyframe pulse (count configurable 2–6), auto-dismiss. Verified via Test Flash.
- [x] **FIDO/Titan sniffer** — IOHIDManager, usage page `0xF1D0`, non-exclusive open, CTAPHID
      parser. Detects `KEEPALIVE/UP_NEEDED` (touch requested) vs response (touched ✅) vs
      `ERROR` (cancelled). Verified: attaches to "Titan Security Key v2", zero permission prompts.
- [x] **Menu bar shell** — AppKit status item, no dock icon. Pause/Resume Watching (persisted),
      Test Flash, Settings, Quit.
- [x] **Icon as status light** — idle: plain shield · alerting: amber · success: green for 4s
      after confirmed touch. Green only on real touch, not cancel.
- [x] **Settings** — 4 gradient color presets (amber/cyan/magenta/lime), reminder re-pulse timer
      (off/15/30/60s), flash count, launch at login (SMAppService).
- [x] **App icon** — navy tile, gold gradient bolt-shield w/ glow. `iconutil` pipeline in Makefile.
- [x] **Singleton** — second instance exits on launch (verified: 1 survivor). `make install`
      pkills old instance first.
- [x] **Install** — `/Applications/Flash.app`, terminal-free lifecycle.

## ⏳ Blocked on user: LIVE TITAN TEST (make-or-break)

- [ ] Chrome → webauthn.io → Register → borders flash amber on their own, icon goes amber
- [ ] Touch key → icon green 4s → log shows `UP_NEEDED` then `response received — touch done ✅`
- [ ] Cancel instead of touch → returns to idle, NO green
- [ ] Check `~/Library/Logs/Flash.log` if anything's off

## 🔨 Remaining engines (build after live test passes)

- [x] **Auth-prompt watcher** (built, untested on a Mac) — window-owner polling, no AX
      permission needed. Owners: SecurityAgent, coreautha, pinentry-mac. Verify the
      Touch ID owner name with FLASH_DEBUG_WINDOWS=1.
- [x] **Git waiting-on-you** (built, untested) — flash-askpass for core.askPass + SSH_ASKPASS
      (launchctl toggle). Verify ssh's SSH_ASKPASS_PROMPT=none touch notification fires with
      SSH_ASKPASS_REQUIRE=force and no DISPLAY.
- [x] **Activity log** (built, untested) — FSEvents on reflogs + optional global hooks for
      attribution. Hook forwarding verified on Linux git (repo hooks still block).
- [x] Settings split into Alerts / Detection / About tabs at a fixed, screen-capped size (the single page ran under the Dock).
- [ ] ~~GUI password-dialog watcher~~ superseded by the auth-prompt watcher above (task #5)
      AX observer on new windows system-wide; trigger when window contains `AXSecureTextField`.
      Needs Accessibility permission (one-time grant, add onboarding prompt + deep link to
      System Settings). Catch: SecurityAgent auth dialogs, app unlock sheets, keychain prompts.
      Resolve = window closes. Success vs cancel: green only if dialog closed by confirmation —
      likely not distinguishable via AX; default to success on close, revisit if it annoys.
- [ ] **Terminal prompt watcher** (task #6)
      Poll AX text of Terminal.app + Ghostty windows (~1s cadence or on AXValueChanged).
      Match live prompt at cursor: `Password:`, `password for`, `passphrase`, `sudo`.
      Debounce per-window; ignore matches in scrollback (must be in last visible lines).
      Resolve when prompt text disappears. Success = new shell prompt appeared after; cancel
      = Ctrl+C (`^C` seen). Best effort — this engine is the soft one, false-negative tolerant.
- [ ] Wire both into WatchManager start/stop so Pause kills all engines.

## ✨ Polish backlog (post-MVP, user mentioned interest)

- [x] Success ripple/animation on touch — green rings collapse inward; toggle in Settings,
      "Test Success" in menu. **Needs eyes on real hardware.**
- [ ] **Comet chase alert** (built, untested on a Mac) — two comets race top-centre →
      bottom-centre, flare + shockwave on meet. Default alert style; reminders escalate to
      classic; Reduce Motion forces classic. Tune: tail lengths/alphas, travel 0.95s, 2 passes.
- [ ] **Marquee / Target lock / Heartbeat** (built, untested on a Mac) — extra alert styles
      in `AlertEffects.swift`, picker + Preview in Settings. Tune speeds/timings on real screens.
- [ ] Reminder is Off by default → a missed comet never escalates. Consider a one-shot
      auto-escalation (~8s) when reminders are off.
- [x] Touch counter / stats in menu (today: N touches) — menu-bar panel
- [ ] Subtle success sound (optional, off by default)
- [ ] Per-trigger colors (gold = Titan, blue = password) — 5-line diff in pulseAll
- [ ] Caps-lock LED blink as secondary channel (Twitter-hack homage, IOKit LED control)
- [ ] Flash display picker (all displays vs prompt's display) — default stays "all"
- [x] Icon state for "paused" — dimmed shield (`appearsDisabled`)

## 📦 Distribution (when solid)

- [x] Sign with Developer ID
- [x] Notarize + staple
- [x] `make release` target: versioned zip / dmg
- [ ] **Move helper scripts out of the app bundle** (hardening, not a fix for the dialog below).
      Claude's settings run `flash-agent-hook` from inside `/Applications/Flash.app`, and
      `SSH_ASKPASS` is forced to the bundled `flash-askpass`, so both depend on the bundle being
      allowed to run. On launch, copy them to `~/Library/Application Support/Flash/bin`, point
      the configs there, and refresh the copies on update.

## 🧠 Known gotchas / dev notes

- **"Flash.app can't be opened, Move to Trash" after a reboot (2026-11-02 on v0.3.2, 2026-12-07 on
  v0.4.0, both macOS 27.2).** On 12-07 the login launch, right after an OS update, got
  `GK evaluateScanResult: 0` → `Prompt shown (6, 0)` → `Terminating process due to Gatekeeper
  rejection`, with `Error checking with notarization daemon: 3` around it. The build was fine:
  Developer ID, stapled ticket, `spctl` said "Notarized Developer ID". What set Flash apart was its
  quarantine flag, `0181`: quarantined but never approved (bit 0x40 unset). LLMBar (no
  quarantine), PortPilot and Runic (`01c1`, approved) passed the same check at the same moment.
  How it got there: on 11-20 `brew upgrade --cask flash` put the notarized 0.4.0 over a running
  `make install` build, and it then ran for weeks without macOS ever recording an approval. The
  exact silent-allow path isn't proven; the 11-20 system log has rotated out.
  - Check: `make check-install` flags a pending quarantine, a non-Developer-ID build or a missing ticket.
  - Recover: press Done (never Move to Trash), then System Settings → Privacy & Security → Open
    Anyway. Removing the flag (`xattr -dr com.apple.quarantine`) also works but skips Gatekeeper.
  - Read `syspolicyd` before dismissing the dialog. Use `/usr/bin/log`, since `log` is a zsh builtin.

- CTAPHID report may carry a leading report-ID byte on some stacks — parser checks offset 0
  then retries at offset 1. If a future key isn't detected, log the raw report first.
- Sniffer callbacks arrive on main runloop (commonModes). Keep it that way.
- Finder caches app icons aggressively — after `make icon`, reinstall + `killall Finder`.
- Releases are Developer ID signed; local builds are ad-hoc. TCC (Accessibility) grants bind to
  the binary signature, so switching between the two re-prompts once.
- `FidoSniffer` buffers are deallocated on stop(); restart path verified once — keep an eye.
