<div align="center">

# amphetamine-guard

**Keeps a closed-lid Mac awake for the whole Amphetamine session, even when a remote-access tool turns sleep back on.**

An unofficial add-on for Amphetamine 5.x's Power Protect.

[![For Amphetamine 5.x](https://img.shields.io/badge/for-Amphetamine%205.x-ff9a3c)](#requirements)
[![macOS · Apple silicon](https://img.shields.io/badge/macOS-Apple%20silicon-1f2328?logo=apple&logoColor=white)](#requirements)
[![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)](src/main.swift)
[![License: MIT](https://img.shields.io/badge/license-MIT-2da44e)](LICENSE)

**English** · [简体中文](README_zh.md)

[The problem](#the-problem) · [How it works](#how-it-works) · [Install](#install) · [Limitations](#known-limitations) · [Amphetamine 6](#amphetamine-6-and-macos-27)

</div>

> [!NOTE]
> This project is not affiliated with or endorsed by Amphetamine or its developer. Amphetamine™ and PowerProtect are trademarks of William Gustafson. This repository contains no part of the Amphetamine app.

## The problem

[Amphetamine](https://apps.apple.com/app/id937984704) can keep a MacBook awake with its lid closed (Closed-Display Mode). Its optional [Power Protect](https://github.com/x74353/Amphetamine-Power-Protect) script does this by running `pmset -a disablesleep 1` when a session starts and `disablesleep 0` when it ends.

`SleepDisabled` is a single setting shared by the whole Mac. Some remote-access tools, such as UU Remote, periodically set it back to `0`. The Mac then sleeps with the lid closed in the middle of a session, and the remote connection drops.

amphetamine-guard watches that setting during the session and turns it back on.

| | Power Protect alone | With amphetamine-guard |
| :-- | :-- | :-- |
| Another app sets `SleepDisabled=0` | The Mac sleeps with the lid closed | Restored to `1`; about 80 ms in testing |
| An app keeps fighting over the setting | n/a | Gives up after 5 restores in 10 s or 10 in 60 s, and turns sleep back on |
| Session ends with the lid closed | Took about 10 minutes to sleep in testing | Asks macOS to sleep once |
| Background cost | none | No process between sessions; during one, about 0.0004% of a CPU core and no disk writes in a 90 s sample |

## How it works

```mermaid
flowchart LR
    A["Amphetamine session<br/>starts"] -->|enable| P["powerProtect.scpt<br/>(patched)"]
    P -->|start| G["guard<br/>(LaunchAgent)"]
    G -->|"SleepDisabled = 1"| S(("macOS power<br/>settings"))
    U["Remote-access tool"] -.->|"sets 0"| S
    S -.->|"change notification"| G
    E["Session ends"] -->|disable| P
    P -->|stop| G
    G -->|"restore 0, sleep once<br/>if the lid is closed"| S
```

- **On demand only.** The patched Power Protect script calls `amphetamine-guard start` when Amphetamine enables Power Protect and `stop` when it disables it. The LaunchAgent has `RunAtLoad=false` and runs the guard only while a session file exists, so nothing runs between sessions.
- **One session at a time.** On start, the guard checks the Amphetamine process, its start time and its actual sleep assertion, and identifies the session by the assertion's `GlobalUniqueID`.
- **Watching.** During a session it listens for power-preference notifications, IOKit events and changes to the power settings file. A read-only check also runs every 10 seconds as a fallback. In a steady state it runs no shell commands and writes nothing.
- **Restoring.** Only when it actually finds `SleepDisabled=0`, it runs `pmset -a disablesleep 1` once, through the sudo rule Power Protect already installed. It adds no new privileges.
- **Limits.** Spaced-out restores are unlimited. More than 5 restores in 10 seconds or 10 in 60 seconds means another app is fighting over the setting: the guard restores normal sleep, stops, and tries to show a notification. A new session resets the limit; the same session cannot.
- **Ending.** When the session ends, the guard restores `SleepDisabled=0`. If the lid is still closed and no Amphetamine assertion or newer session exists, it calls [`IOPMSleepSystem`](https://developer.apple.com/documentation/iokit/1557121-iopmsleepsystem) once. With the lid open, in an unknown state or after a failure, it does not request sleep.
- **Safety exits.** The guard also ends protection when Amphetamine quits, its assertion disappears, the Mac reaches a critical temperature or the battery drops to 10%.

The full design, in Chinese, is in [docs/DESIGN_zh.md](docs/DESIGN_zh.md). The change to Power Protect's script is in [patches/powerProtect.diff](patches/powerProtect.diff).

## Requirements

- An Apple silicon MacBook with **Amphetamine 5.x** from the Mac App Store.
- Amphetamine's **Power Protect** installed. It provides `~/Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt` and the sudo rule `/etc/sudoers.d/amphetamine_PowerProtect`.
- The Command Line Tools (`xcode-select --install`) and the system `python3`.

## Install

End any Amphetamine session first. Every script refuses to run during a session.

```sh
git clone https://github.com/jerrymaxxx8/amphetamine-guard.git
cd amphetamine-guard

# 1. Build the guard and run its self-tests
mkdir -p build
xcrun swiftc -O -swift-version 5 -import-objc-header src/Native.h \
  -module-cache-path /private/tmp/amphetamine-guard-swift-cache \
  src/Policy.swift src/main.swift -o build/amphetamine-guard
./build/amphetamine-guard self-test

# 2. Generate the patched Power Protect script and the LaunchAgent for this account
python3 prepare.py

# 3. Install
python3 install.py
```

`install.py` installs only if Power Protect's script is byte-identical to `backups/powerProtect.original.scpt`, the unmodified script from Power Protect for Amphetamine 5.x. It keeps a copy of that original, and removes what it created if a step fails. It does not touch the sudo rule.

| What | Where |
| :-- | :-- |
| Guard and its event log | `~/Library/Application Support/AmphetamineGuard/` |
| LaunchAgent | `~/Library/LaunchAgents/local.amphetamine.session-guard.plist` |
| Patched script | `~/Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt` |
| Original script | `original/powerProtect.scpt` in the guard's folder, and `backups/` here |

### Check, update, remove

```sh
# Read-only status
"$HOME/Library/Application Support/AmphetamineGuard/amphetamine-guard" status

# Update an installed guard after rebuilding (step 1)
python3 update.py

# Restore the original Power Protect script and remove the guard
python3 rollback.py
```

`update.py` replaces only the guard binary, and only if the installed script is byte-identical to `build/powerProtect.scpt`. A script compiled on another macOS version differs in bytes, so after a fresh clone `update.py` refuses; run `rollback.py` and then `install.py` instead.

`rollback.py` moves the removed guard and its logs into `backups/removed-guard-<time>/` instead of deleting them. If `status` shows `recoveryPending=true`, a restore failed earlier: end the session and run the guard's `stop` to retry.

## Known limitations

- **Quick restarts.** If a session ends and a new one starts within a very short time, or a script replaces a running session, Amphetamine creates the new assertion but may not call Power Protect's `enable` handler, so the guard does not start for that session. The cause is inside Amphetamine and has not been worked around.
- **A shared switch.** `SleepDisabled` cannot record which app set it. Like the original Power Protect, the guard sets it to `0` when the session ends.
- **Races.** The guard rechecks its state before asking macOS to sleep, but other apps and lid events are not under its lock, so very small timing races remain possible.
- **Not covered.** Network or remote-service failures are outside what the guard handles.

## Testing

`./build/amphetamine-guard self-test` checks the restore limits, persistence across restarts, 1,000 spaced reconnects, and the end-of-session sleep decisions.

Scripts in `tests/` exercised the installed guard on a real Mac. Their results are in `build/*.json`:

- enabling and stopping from Amphetamine, sessions expiring, and different sessions' assertions;
- a real `pmset` write imitating a remote-access tool: restored 61 ms after the write;
- killing only the guard, to check that launchd restarts it and keeps its limits;
- the restore limits, refusal to re-enable, and recovery in a new session;
- steady-state CPU use, kernel disk-write counts, and unchanged logs and state files;
- end-of-session sleep with the lid open, repeated stops, new sessions and timed expiry.

In a 30-minute closed-lid test on 22 September 2026, all 8 remote connections succeeded and all 3 periodic overrides by UU Remote were restored. A full closed-lid run that ends by expiry and sleeps, and use after a system restart, still need manual verification.

## Amphetamine 6 and macOS 27

The developer has rebuilt Amphetamine for macOS 27 as **Amphetamine 6**, in TestFlight beta as of December 2026, with a new [PowerProtect 3](https://github.com/x74353/Amphetamine#powerprotect-for-amphetamine-6-). PowerProtect 3 is a background service that runs as an administrator: about once a second it checks whether Amphetamine holds a PowerProtect assertion and sets `disablesleep` to match.

- PowerProtect 3 no longer uses `powerProtect.scpt`, so **amphetamine-guard does nothing with Amphetamine 6**.
- Because it rechecks every second, PowerProtect 3 may already handle tools that reset the setting. This has not been tested here.

If you move to Amphetamine 6, end any session and run `python3 rollback.py` first.

## Layout

```
src/            the guard (Swift): main.swift, Policy.swift (restore limits and end-of-session rules)
prepare.py      generates the patched script and the LaunchAgent into build/
install.py      first installation       update.py   replaces an installed guard
rollback.py     restores the original
patches/        the change to Power Protect's script, as a diff
backups/        the original Power Protect script (source and compiled) and its license
tests/          measurement and integration scripts
build/          test results (*.json) and the generated script; binaries are not committed
docs/           the full design notes (Chinese)
```

## License and credits

amphetamine-guard is released under the [MIT License](LICENSE).

The original Power Protect script in `backups/`, and the parts of `build/powerProtect.applescript` taken from it, are © 2023 William Gustafson under the MIT License ([backups/LICENSE-PowerProtect](backups/LICENSE-PowerProtect)).
