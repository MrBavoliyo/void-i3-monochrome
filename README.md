# Berserk Monochrome

![License: MIT](https://img.shields.io/badge/License-MIT-black?style=flat-square)
![Platform](https://img.shields.io/badge/platform-Void%20Linux-black?style=flat-square)

A strict black / white / grey (`#000000`, `#ffffff`, `#333333`) i3 desktop for Void Linux, inspired by the monochrome aesthetic of the Berserk manga — without reproducing copyrighted panels. The wallpaper is an original ink-style illustration.

> **Personal project.** This repository is a personal setup, written for my own use. It is not an official product, and it is intended to be modified: every script is plain Bash, self-contained, and safe to edit or fork.

## Contents

- [What this is](#what-this-is)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Usage](#usage)
- [Repository layout](#repository-layout)
- [How it works](#how-it-works)
- [Safety guarantees](#safety-guarantees)
- [Testing](#testing)
- [Troubleshooting](#troubleshooting)
- [Modifying this project](#modifying-this-project)
- [License](#license)

## What this is

A set of Void Linux packages and dotfiles that produce a minimal, monochrome i3 desktop: i3, Polybar, Alacritty, Rofi, feh, Picom, Dunst, zsh, Neovim and more. The installer deploys all payloads into your home directory, manages packages via `xbps`, enables only the required services, records everything in a state manifest, and can verify or uninstall cleanly.

## Features

- **i3** — tiling window manager with monochrome gaps/borders, feh wallpaper, resize mode
- **Polybar** — bar with workspaces, CPU/memory/battery/network, i3 integration (single instance via PID file)
- **Alacritty** — terminal with JetBrainsMono Nerd Font
- **Rofi** — application launcher / window switcher
- **feh** — wallpaper management (`feh --bg-fill`)
- **Picom** — compositor
- **Dunst** — notifications
- **zsh** — minimal monochrome zsh config (secure `compinit`, no `compinit -u` fallback)
- **X session** via `.xinitrc` (`exec dbus-run-session -- i3`)
- **Transactional installer** — preflight checks, lock, backup of existing user files, deployment, service enablement, post-install verification, and automatic rollback on failure
- **Recovery** — an interrupted transaction can be recovered with `./install.sh --recover`
- **Strict state manifest** — every deployed file, symlink, service link, package and backup is recorded in `~/.local/state/void-i3-monochrome/manifest.tsv`; the manifest is validated strictly before any destructive operation

## Requirements

- Void Linux (the installer targets Void; `--allow-non-void` exists only for development/testing)
- `bash`, `git`, `sha256sum`, `awk`, `realpath`, `find`
- `xbps-install` / `xbps-query` for package installation and queries
- A graphical session is needed for the Polybar runtime check (skipped when `DISPLAY` is unset)

## Installation

```bash
git clone https://github.com/MrBavoliyo/void-i3-monochrome.git
cd void-i3-monochrome
./install.sh
```

The installer will:

1. Check the OS (Void), run as a non-root user, check network and disk space
2. Run the interrupted-transaction recovery gate and acquire a lock
3. Resolve and install required packages via `xbps-install -S -y`
4. Back up existing user configs (selective; preserves prior backups)
5. Deploy payloads (copy mode by default, `--symlink` for symlink placement)
6. Write `~/.xinitrc` (`exec dbus-run-session -- i3`, executable)
7. Enable services (dbus, elogind, alsa; NetworkManager only when no conflicting manager exists; never PulseAudio; existing links are never overwritten)
8. Hash + record deployed files in the state manifest
9. Run verification; on failure it offers rollback (restore backups, remove deployed files)

## Usage

```bash
./install.sh --help
./install.sh --symlink            # symlink placement instead of copy
./install.sh --yes                # non-interactive
./install.sh --dry-run            # show the plan; change nothing
./install.sh --with-optional      # also install optional extras (zathura, fastfetch, ...)
./install.sh --with-hardware      # also install hardware-specific packages (Intel/libinput)
./install.sh --recover            # recover an interrupted transaction
./install.sh --no-verify          # skip the post-install verification

./verify.sh                       # post-install verification
./uninstall.sh                    # interactive uninstall
./uninstall.sh --yes              # non-interactive
./uninstall.sh --dry-run          # read-only report
./uninstall.sh --remove-packages  # also remove net-new packages (consent required)
```

`.xinitrc` content:

```bash
exec dbus-run-session -- i3
```

`sudo` is never used for HOME operations; the only privileged step is `xbps-install` for system packages and service-link creation.

## Repository layout

```text
install.sh             transactional installer
uninstall.sh          state-aware uninstaller
verify.sh             post-install verification
lib/common.sh         logging, colors, dry-run, state-dir constants
lib/manifest.sh       central XBPS manifest (required / optional / hardware / build)
lib/validate.sh       strict deploy-path validation (approved HOME prefixes, symlink-target checks)
lib/state.sh          installation-state manifest + strict schema validation
tests/run-tests.sh    35-scenario test suite (temp HOME, mocked xbps/network/i3)
i3/.config/i3/config  i3 config
polybar/.config/polybar/config.ini, launch.sh
alacritty/.config/alacritty/alacritty.toml
rofi/.config/rofi/config.rasi
zsh/.zshrc
wallpapers/berserk.png
```

## How it works

- **Transactions.** `begin_transaction` seeds the manifest with `transaction_state=in-progress` before any destructive step, so a crash leaves a detectable marker.
- **Rollback.** SIGINT/SIGTERM traps roll back partial changes. On any failure the transaction is marked `failed` and the recorded backup is restored.
- **Recovery.** The next run detects an `in-progress` transaction and refuses to continue until you pass `--recover` (or confirm). `--recover` removes partial deploys, restores the recorded backup, removes created service links, and deletes the manifest.
- **Backups.** Existing files are copied (via `cp -a`) into a unique `~/.dotfiles_backup/<timestamp>/` directory. The original backup dir is preserved across upgrades; `backup_history` records all of them.
- **Package ownership.** The installer snapshots packages that were already installed. On uninstall, only net-new packages may be removed — and only with explicit consent; pre-existing packages are never touched.
- **Manifest.** `~/.local/state/void-i3-monochrome/manifest.tsv` holds key rows (`version`, `mode`, `repo_dir`, `version_tag`, `transaction_state`, `backup_dir`, `backup_history`, `optional_requested`, `hardware_requested`, `complete`) and list rows (`pkg_new`, `pkg_preexisted`, `service_link`, `deployed`, `deployed_link`). Every destructive operation validates it strictly first: unknown keys, bad hashes, duplicate paths, or out-of-bounds symlink targets are refused.

## Safety guarantees

- `--dry-run` is always read-only: it never touches the manifest, lock, backups or configs.
- The uninstaller is built strictly on the state manifest — there is no fallback deletion. If the manifest is missing or invalid it refuses to do anything.
- User-modified files are preserved (never overwritten).
- Service links and package removal are only undone when the manifest recorded them as created by this project.

## Testing

```bash
bash tests/run-tests.sh
```

35 scenarios, run with a temporary `HOME` and mocked `xbps`, network, `i3`, `polybar` and `fc-match` commands — no real packages are installed during tests.

## Troubleshooting

- **"Not a Void system"** — the installer targets Void Linux; use `--allow-non-void` only for development/testing.
- **Interrupted install** — run `./install.sh --recover`; it restores the recorded backup and removes partial changes.
- **Verify fails** — run `./verify.sh` for the detailed check list; usually a missing package, a user-modified config (hash mismatch), or a missing executable.
- **Rollback** — if verification fails, the installer offers rollback; you can also restore a previous backup manually from `~/.dotfiles_backup/<timestamp>/`.

## Modifying this project

This is a personal project. The scripts are plain Bash and are meant to be read, changed and forked. Suggested starting points:

- Edit the payloads under `i3/`, `polybar/`, `alacritty/`, `rofi/`, `zsh/`, `wallpapers/`.
- Adjust `lib/manifest.sh` categories to change which packages are required/optional/hardware.
- Adjust `lib/validate.sh` rules to change which deploy paths are accepted.
- Rerun `bash tests/run-tests.sh` after any change.

## License

MIT
