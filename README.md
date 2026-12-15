# Berserk Monochrome

[![License](https://img.shields.io/github/license/MrBavoliyo/void-i3-monochrome?style=flat-square&color=333333)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Void%20Linux-333333?style=flat-square)
[![CI](https://img.shields.io/github/actions/workflow/status/MrBavoliyo/void-i3-monochrome/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/MrBavoliyo/void-i3-monochrome/actions/workflows/ci.yml)

![Berserk Monochrome desktop](screenshots/desktop.png)

A strict black / white / grey (`#000000`, `#ffffff`, `#333333`) i3 desktop for Void Linux, inspired by the monochrome aesthetic of the Berserk manga — without reproducing copyrighted panels. The wallpaper is an original ink-style illustration.

> **Personal project.** This repository is a personal setup, written for my own use. It is not an official product, and it is intended to be modified: every script is plain Bash, self-contained, and safe to edit or fork.

## Contents

- [Overview](#overview)
- [Objectives and goals](#objectives-and-goals)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Usage](#usage)
- [Architecture](#architecture)
- [Repository layout](#repository-layout)
- [How it works](#how-it-works)
- [Backups in detail](#backups-in-detail)
- [Safety guarantees](#safety-guarantees)
- [Testing](#testing)
- [Troubleshooting](#troubleshooting)
- [Contributing](#contributing)
- [Modifying this project](#modifying-this-project)
- [License](#license)

## Overview

A set of Void Linux packages and dotfiles that produce a minimal, monochrome i3 desktop: i3, Polybar, Alacritty, Rofi, feh, Picom, Dunst, zsh, Neovim and more. The installer deploys all payloads into your home directory, manages packages via `xbps`, enables only the required services, records everything in a state manifest, and can verify or uninstall cleanly.

## Documentation

- [docs/KEYBINDINGS.md](docs/KEYBINDINGS.md) — the full keybinding reference.
- [docs/CUSTOMIZATION.md](docs/CUSTOMIZATION.md) — what each config file controls and how to change it.
- [docs/INSTALL-RECOVERY.md](docs/INSTALL-RECOVERY.md) — installer options, uninstall, rollback and recovery.

## Objectives and goals

- **Safety first.** `--dry-run` is always read-only; destructive operations (uninstall, recovery) validate the state manifest strictly first; there is no fallback deletion.
- **Transactional.** Existing user files are backed up before deployment; if anything fails, the transaction rolls back to the backup.
- **Crash recovery.** An interrupted transaction is detected and can be recovered with `./install.sh --recover`.
- **Precise ownership.** Only packages installed by the setup (net-new) may be removed; pre-existing packages are never touched.
- **Reproducibility.** Every deployed file is hashed and its permission mode recorded in a manifest; verification checks packages, executables, config syntax, fonts, hashes, modes and symlink targets.
- **User files preserved.** User-modified files are never overwritten or removed.

## Features

- **i3** — tiling window manager with monochrome gaps/borders, feh wallpaper, resize mode. Full keybinding set in [docs/KEYBINDINGS.md](docs/KEYBINDINGS.md).
- **Polybar** — bar with workspaces, CPU/memory/battery/network, i3 integration (single instance via PID file). Hardware-adaptive: battery, adapter and network interface are detected at bar start and stay env-overridable.
- **Alacritty** — terminal with JetBrainsMono Nerd Font.
- **Rofi** — application launcher / window switcher.
- **feh** — wallpaper management (`feh --bg-fill`).
- **Picom** — compositor.
- **Dunst** — notifications.
- **zsh** — minimal monochrome zsh config (secure `compinit`, no `compinit -u` fallback).
- **X session** via `.xinitrc` (`exec dbus-run-session -- i3`).
- **Transactional installer** — preflight checks, lock, backup of existing user files, deployment, service enablement, post-install verification, and automatic rollback on failure.
- **Recovery** — an interrupted transaction can be recovered with `./install.sh --recover`.
- **Strict state manifest** — every deployed file, symlink, service link, package and backup is recorded in `~/.local/state/void-i3-monochrome/manifest.tsv`; the manifest is validated strictly before any destructive operation.

## Requirements

- Void Linux (the installer targets Void; `--allow-non-void` exists only for development/testing).
- `bash`, plus the commands `install.sh` checks for: `xbps-install`, `xbps-query`, `flock`, `sha256sum`, `realpath`, `find`, `sort`, `awk`, `sed`.
- `git` to clone the repository (not checked by the installer itself).
- A graphical session is needed for the Polybar runtime check (skipped when `DISPLAY` is unset).

The required package set provides a working Xorg baseline from a TTY:
`xorg-minimal` (X server), `xinit` (`startx`), `xauth` (X authentication),
`mesa-dri` (Mesa for modesetting), `xset`, `xf86-input-libinput` (input
support) and `elogind`. Hardware-specific video drivers (e.g.
`xf86-video-intel`) are optional (`--with-hardware`). The audio stack
(PipeWire + WirePlumber) is opt-in via `--with-audio` and is never
installed by default because it may conflict with an existing audio
server.

## Installation

```bash
git clone https://github.com/MrBavoliyo/void-i3-monochrome.git
cd void-i3-monochrome
./install.sh
```

The installer will:

1. Check the OS (Void), run as a non-root user, check network and disk space.
2. Run the interrupted-transaction recovery gate and acquire a lock.
3. Resolve and install required packages via `xbps-install -S -y`.
4. Back up existing user configs (selective; preserves prior backups).
5. Deploy payloads (copy mode by default, `--symlink` for symlink placement).
6. Write `~/.xinitrc` (`exec dbus-run-session -- i3`, executable).
7. Enable services (dbus, elogind, alsa; NetworkManager only when no conflicting manager exists; never PulseAudio; existing links are never overwritten).
8. Hash + record deployed files in the state manifest.
9. Run verification; on failure it offers rollback (restore backups, remove deployed files).

Full option reference, uninstall, rollback and recovery: [docs/INSTALL-RECOVERY.md](docs/INSTALL-RECOVERY.md).

## Usage

```bash
# Install with defaults
./install.sh

# Preview the plan without changing anything
./install.sh --dry-run

# Install using symlinks instead of copies
./install.sh --symlink

# Non-interactive (accept defaults)
./install.sh --yes

# Also install optional extras (zathura, fastfetch, ...)
./install.sh --with-optional

# Also install hardware-specific packages (GPU drivers)
./install.sh --with-hardware

# Also install the audio stack (pipewire, wireplumber)
./install.sh --with-audio

# Force the GPU driver family instead of lspci detection
./install.sh --gpu-driver=nvidia   # intel|amd|nvidia|vmware|virtio|hyperv

# Recover an interrupted transaction
./install.sh --recover

# Skip the post-install verification
./install.sh --no-verify

# Verify the installation
./verify.sh

# Remove the installation (interactive; add --yes for non-interactive,
# --remove-packages to also remove net-new packages)
./uninstall.sh
./uninstall.sh --yes
./uninstall.sh --remove-packages
```

`.xinitrc` content:

```bash
exec dbus-run-session -- i3
```

`sudo` is never used for HOME operations; the only privileged step is `xbps-install` for system packages and service-link creation.

### Keybindings

`Mod` is the Super/Windows key (`Mod4`). The full reference — focus, moves, splits, workspaces, resize mode, power keys and autostart guards — is in [docs/KEYBINDINGS.md](docs/KEYBINDINGS.md). The essentials:

| Binding | Action |
|---|---|
| `Mod` + `Enter` | Open a terminal (Alacritty) |
| `Mod` + `Space` | Application launcher (Rofi `drun`) |
| `Mod` + `q` | Window switcher (Rofi `window`) |
| `Mod` + `1`–`0` | Switch to workspace |
| `Mod` + `Shift` + `1`–`0` | Move container to workspace |
| `Mod` + `c` | Kill focused window |
| `Mod` + `r` | Resize mode |
| `Mod` + `Shift` + `e` | Exit i3 (with confirmation) |
| `Mod` + `Shift` + `s` / `x` | Suspend / poweroff (via `loginctl`) |

## Architecture

```mermaid
flowchart LR
    subgraph repo [Repository]
        install[install.sh]
        uninstall[uninstall.sh]
        verify[verify.sh]
    end
    subgraph home [HOME]
        backup[Backups in ~/.dotfiles_backup]
        deploy[Deployed files: .config/*, .zshrc, .xinitrc, wallpapers]
        state[State manifest in ~/.local/state]
    end
    install --> xbps[xbps-install]
    xbps --> pkgs[Package ownership: pkg_new / pkg_preexisted]
    backup --> deploy
    deploy --> state
    state --> uninstall
    state --> verify
```

## Repository layout

```text
install.sh             transactional installer
uninstall.sh           state-aware uninstaller
verify.sh              post-install verification
lib/common.sh          logging, colors, dry-run, state-dir constants
lib/manifest.sh        central XBPS manifest (required / optional / hardware / build)
lib/validate.sh        strict deploy-path validation (approved HOME prefixes, symlink-target checks)
lib/state.sh           installation-state manifest + strict schema validation
lib/journal.sh         write-ahead transaction journal (planned/done records)
tests/run-tests.sh     81-scenario test suite (temp HOME, mocked xbps/network/i3/polybar)
tests/live-matrix.sh   live-host smoke matrix (real binaries, scratch HOMEs)
i3/.config/i3/config   i3 config
polybar/.config/polybar/config.ini, launch.sh
alacritty/.config/alacritty/alacritty.toml
rofi/.config/rofi/config.rasi
zsh/.zshrc
wallpapers/berserk.png
screenshots/           desktop screenshots (shown above)
docs/                  keybindings, customisation, install & recovery guides
```

## How it works

- **Transactions.** `begin_transaction` seeds the manifest with `transaction_state=in-progress` before any destructive step, so a crash leaves a detectable marker.
- **Write-ahead journal.** Every destructive operation (backup copy, file deploy, service-link creation, package install) is first recorded in the journal (`lib/journal.sh`, `~/.local/state/void-i3-monochrome/transaction.tsv`) with status `planned`, then marked `done` after it completes. Recovery removes only targets still marked `planned`.
- **Rollback.** SIGINT/SIGTERM traps roll back partial changes. On any failure the transaction is marked `failed` and the recorded backup is restored.
- **Recovery.** The next run detects an `in-progress` transaction and refuses to continue until you pass `--recover` (or confirm). `--recover` removes partial deploys, restores the recorded backup, removes created service links, and deletes the manifest.
- **Backups.** Existing files are copied (via `cp -a`) into a unique `~/.dotfiles_backup/<timestamp>/` directory. Every copy is verified against its source before the transaction continues — entry types, symlink targets, permission modes, and a sha256 of each file's contents — so a corrupted copy fails the install instead of silently replacing user data. The original backup dir is preserved across upgrades; `backup_history` records all of them.
- **Package ownership.** The installer snapshots packages that were already installed. Ownership is recorded in the manifest — including on the failure path: a failed install records the full classification (`pkg_new`/`pkg_preexisted`) before rolling back, and retries and upgrades preserve prior ownership, so net-new packages are never re-classified as pre-existing. On uninstall, only net-new packages may be removed — and only with explicit consent; pre-existing packages are never touched.
- **Hardware detection.** GPU driver family (via `lspci`, precedence nvidia > amd > intel > vmware/virtio/hyperv), battery name and virtualization are detected from the live system and drive `--with-hardware` package selection; `--gpu-driver=KIND` overrides detection. Polybar battery/adapter/interface names are detected at bar start by `launch.sh` and remain env-overridable.
- **Audio detection.** The audio backend (pipewire / pulseaudio / alsa / none) is probed via `wpctl`, `pactl`, `amixer`+`aplay`; `verify.sh` reports it, and i3 volume binds fall back from pamixer to amixer so plain-ALSA hosts keep working. `AUDIO_BACKEND` pins the probe.
- **Graceful startup.** Every i3 autostart exec is dependency-guarded (`command -v`); long-running daemons (picom, dunst) check `pgrep` first so restarts never leave duplicates; the wallpaper falls back to a solid black root window (xsetroot) when feh is absent.
- **Manifest.** `~/.local/state/void-i3-monochrome/manifest.tsv` holds key rows (`version`, `mode`, `repo_dir`, `version_tag`, `transaction_state`, `backup_dir`, `backup_history`, `optional_requested`, `hardware_requested`, `complete`) and list rows (`pkg_new`, `pkg_preexisted`, `service_link`, `deployed`, `deployed_link`). `deployed` rows record the file's path, sha256 and permission mode (the mode field is optional for manifests written before mode tracking). Every destructive operation validates it strictly first: unknown keys, bad hashes, bad modes, duplicate paths, or out-of-bounds symlink targets are refused.

## Backups in detail

Each backed-up target is recorded in the manifest as a `backup` row
(`backup<TAB>path`). On uninstall, the most recent backup snapshot for
each target is restored (per-target, via `backup_history`). Files that
the user modified after the last install are preserved, never overwritten.

On a re-install or upgrade, a target whose current content hash and
permission mode still match the previous manifest's record is skipped —
it is still project-managed and unchanged, so no new backup copy is
taken (and no empty backup directory is left behind). Directory targets
are never skipped; they are always re-copied.

## Safety guarantees

- `--dry-run` is always read-only: it never touches the manifest, lock, backups or configs.
- The uninstaller is built strictly on the state manifest — there is no fallback deletion. If the manifest is missing or invalid it refuses to do anything.
- User-modified files are preserved (never overwritten).
- Service links and package removal are only undone when the manifest recorded them as created by this project.

## Testing

```bash
bash tests/run-tests.sh    # 81 scenarios / 285 assertions (286 with real polybar present), fully mocked
bash tests/live-matrix.sh  # live-host smoke matrix, real binaries
```

The mocked suite runs with a temporary `HOME` and mocked `xbps`, network, `i3`, `polybar` and `fc-match` commands — no real packages are installed during tests. When a real `i3`, `rofi` or `polybar` binary is present on the host, the suite also runs a headless parse check against the deployed configs.

### Coverage matrix

| Category | Scenarios |
|---|---|
| CLI surface: `--help`, `--version`, bad args, invalid mode | 1–4 |
| Dry-run is read-only (state dir, lock, backup, existing manifest) | 5–8, 25 |
| Fresh install — copy mode (i3, wallpaper, .zshrc, .xinitrc, exec mode) | 9–12, 64 |
| Fresh install — symlink mode (links, targets, dangling-link verify) | 14, 26, 33 |
| Mode switching copy ⇄ symlink round-trip | 81 |
| Upgrade / re-install preserves user data and original backup dir | 29, 57, 61 |
| Repeat install idempotency | 49, 61 |
| Backup integrity: verified copies, nested files, symlinks, empty dirs, corruption caught | 13, 42, 44, 52, 60, 62 |
| Selective restoration: uninstall restores backups, preserves user-modified files | 21, 28, 35, 57, 58 |
| Interrupted install / recovery: gate, `--recover`, journal-authoritative rollback, SIGINT | 25, 32, 45, 53, 56, 63 |
| Package rollback: failure path, ownership classification, retry | 24, 50, 59 |
| Full uninstall: state-managed removal, dry-run, refusal on corrupt manifest | 21, 22, 26, 30, 35, 39 |
| Hardware adaptability: GPU/battery/virt detection, `--gpu-driver` override, polybar iface/battery/adapter, audio backend | 65–73 |
| Missing optional deps & graceful degradation: verify on missing pkg, TTY polybar skip, launch.sh without polybar, duplicate-daemon guard | 18, 20, 75, 76 |
| Usability: i3 startup guards + power keys, font fallbacks, `$term`, distinct rofi binds, `%ifname%` label | 74, 77–79 |
| Manifest/journal schema strictness: validation, duplicates, field contracts | 15, 16, 30, 34, 37, 38, 45, 47, 48, 51, 54, 55 |
| Verify behaviour: good env, missing pkg, missing config, user-modified file, retargeted symlink | 17–20, 27, 33, 80 |
| Fault injection: lock contention, SIGINT mid-install, corrupt journal/manifest, failed verify | 24, 46, 50, 62, 63 |

### Live-host matrix

`tests/live-matrix.sh` complements the mocked suite by exercising the real host binaries against scratch HOMEs: fresh copy and symlink installs (with the real `polybar` runtime check inside `verify.sh`), upgrade `backup_dir` stability, three consecutive idempotent installs, `--recover` for both semantics (installer-created files rolled back; pre-existing user files restored from backup), full uninstall, and the copy→symlink→copy→symlink round-trip. It needs no network and installs no packages (the `xbps-*` stubs satisfy the package phase).

## Troubleshooting

- **"Not a Void system"** — the installer targets Void Linux; use `--allow-non-void` only for development/testing.
- **Interrupted install** — run `./install.sh --recover`; it restores the recorded backup and removes partial changes.
- **Verify fails** — run `./verify.sh` for the detailed check list; usually a missing package, a user-modified config (hash or mode mismatch), or a missing executable.
- **Polybar shows nothing** — check that `RIGHT_MODULES` / `BATTERY_NAME` / `ADAPTER_NAME` / `NET_IFACE` are set or that `launch.sh` detected them; see [docs/CUSTOMIZATION.md](docs/CUSTOMIZATION.md).
- **Rollback** — if verification fails, the installer offers rollback; you can also restore a previous backup manually from `~/.dotfiles_backup/<timestamp>/`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for contribution guidelines, code of conduct, and setup for contributors.

## Modifying this project

This is a personal project. The scripts are plain Bash and are meant to be read, changed and forked. Suggested starting points:

- Edit the payloads under `i3/`, `polybar/`, `alacritty/`, `rofi/`, `zsh/`, `wallpapers/`. See [docs/CUSTOMIZATION.md](docs/CUSTOMIZATION.md) for what each file controls.
- Adjust `lib/manifest.sh` categories to change which packages are required/optional/hardware.
- Adjust `lib/validate.sh` rules to change which deploy paths are accepted.
- Rerun `bash tests/run-tests.sh` after any change.

## License

MIT — see [LICENSE](LICENSE).
