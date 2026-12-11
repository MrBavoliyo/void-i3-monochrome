# Berserk Monochrome — Void Linux i3 Setup

![License: MIT](https://img.shields.io/badge/License-MIT-black?style=flat-square)
![Platform](https://img.shields.io/badge/platform-Void%20Linux-black?style=flat-square)

A strict black/white/grey (`#000000` / `#ffffff` / `#333333`) i3 desktop for Void Linux, inspired by the monochrome aesthetic of the Berserk manga — without reproducing copyrighted panels. The wallpaper is an original ink-style illustration.

## Features

- **i3** — tiling window manager, monochrome gaps/borders, feh wallpaper, resize mode
- **Polybar** — bar with workspaces, CPU/memory/battery/network, i3 integration
- **Alacritty** — terminal with JetBrainsMono Nerd Font
- **Rofi** — application launcher / window switcher
- **feh** — wallpaper management (`feh --bg-fill`)
- **Picom** — compositor
- **Dunst** — notifications
- **Neovim** — editor
- **zsh** — minimal monochrome zsh config (secure compinit)
- X session via `.xinitrc` (`exec dbus-run-session -- i3`)
- Transactional installer with rollback, recovery and strict state validation

## Architecture

```
lib/manifest.sh   — central XBPS manifest (required / optional / hardware / build)
lib/common.sh     — logging, colors, dry-run, state-dir constants
lib/validate.sh   — strict deploy-path validation (approved HOME prefixes, symlink-target checks)
lib/state.sh      — installation-state manifest + strict schema validation
install.sh        — transactional installer (preflight → lock → recovery gate →
                    resolve → install → backup → deploy → services → verify → mark complete,
                    with rollback on failure, SIGINT/SIGTERM traps, persisted state for recovery)
verify.sh         — post-install verification (packages, executables, i3 syntax, fonts, state, hashes, services)
uninstall.sh      — state-aware uninstaller (safe by default; no fallback deletion)
tests/run-tests.sh — 35-scenario test suite (temp HOME, mocked commands)
```

### Installation state

`~/.local/state/void-i3-monochrome/manifest.tsv` — strict TSV with key rows
(`version`, `mode`, `repo_dir`, `version_tag`, `transaction_state`, `backup_dir`,
`backup_history`, `optional_requested`, `hardware_requested`, `complete`) and list rows
(`pkg_new`, `pkg_preexisted`, `service_link`, `deployed`, `deployed_link`). Every destructive
operation (uninstall, recovery) validates this manifest strictly first — unknown keys, bad
hashes, duplicate paths or out-of-bounds symlink targets are all refused.

### Transactions & recovery

- `begin_transaction` seeds the manifest with `transaction_state=in-progress` **before** any
  destructive step, so a crash leaves a detectable marker.
- SIGINT/SIGTERM traps roll back partial changes.
- The next run detects `in-progress` and refuses to continue until you pass `--recover`
  (or confirm); `--recover` removes partial deploys, restores the recorded backup, removes
  created service links, and deletes the manifest.
- `--dry-run` is always read-only: it never touches the manifest, lock, backups or configs.

### Backups

Existing files are backed up to a unique `~/.dotfiles_backup/<timestamp>/` directory via
`cp -a`. The **original** backup dir is preserved across upgrades (recorded in
`backup_dir`, history in `backup_history`); new backup dirs are appended, never replacing.
Unchanged project-managed files are skipped; user-modified files are always backed up.

### Package ownership

The installer snapshots packages that were already installed before the run. On uninstall,
only packages recorded as **net-new** (`pkg_new`) may be removed — and only with explicit
consent — while `pkg_preexisted` packages are never touched.

## Installation (Void Linux)

```bash
git clone <this-repo> ~/void-i3-monochrome
cd ~/void-i3-monochrome
./install.sh
```

The installer will:

1. Check the OS (Void), non-root user, network and disk space
2. Run the recovery gate (interrupted transaction) and acquire a lock
3. Resolve and install the required packages via `xbps-install -S -y` (per-package fallback)
4. Back up existing user configs (selective; preserves prior backups)
5. Deploy payloads (copy or symlink mode; recursive)
6. Write `~/.xinitrc` (`exec dbus-run-session -- i3`, executable)
7. Enable services (`dbus`, `elogind`, `alsa`; `NetworkManager` only when no conflicting manager
   exists; never PulseAudio; never overwrite existing links)
8. Hash + record deployed files in the state manifest, mark complete
9. Run verification; on failure offer rollback (restore backups, remove deployed files)

Options:

```bash
./install.sh --help
./install.sh --symlink          # symlink placement instead of copy
./install.sh --dry-run          # show the plan; change nothing
./install.sh --yes              # non-interactive
./install.sh --recover          # recover an interrupted transaction
./install.sh --symlink --optional --hardware
./install.sh --no-verify        # skip verification
```

### `.xinitrc`

```bash
exec dbus-run-session -- i3
```

`sudo` is never used for HOME operations; the only privileged step is `xbps-install` for
system packages and service-link creation, both via `sudo`.

## Verification

```bash
./verify.sh
```

Checks: required/optional/hardware packages, executables (`i3`, `i3lock`, `startx`,
`dbus-run-session`, `polybar`, `rofi`, `alacritty`, `feh`, `picom`, `zsh`, `bat`), config
placement, i3 config parse, launch.sh syntax + executable bit, `.xinitrc` content + exec bit,
font resolution, manifest validity + integrity (deployed-file SHA-256 hashes), service links
and backup-dir validity. Graphical/runtime checks (polybar) are skipped when `DISPLAY` is unset.

## Uninstall

```bash
./uninstall.sh                # interactive
./uninstall.sh --yes          # non-interactive
./uninstall.sh --dry-run      # read-only report
./uninstall.sh --remove-packages   # also remove net-new packages (consent required)
```

The uninstaller is built strictly on the state manifest — there is **no** fallback deletion.
If the manifest is missing or invalid it refuses to do anything. User-modified files are
preserved (never overwritten); service links and backups are only touched when recorded by
the manifest.

## Tests

```bash
bash tests/run-tests.sh   # 35 scenarios, temp HOME, mocked xbps/network/i3
```

## Troubleshooting

- **"Not a Void system"** — the installer targets Void Linux; use `--allow-non-void` on other distros to bypass (not recommended, for testing/dev only).
- **Interrupted install** — run `./install.sh --recover`; it restores the recorded backup and removes partial changes.
- **Verify fails** — run `./verify.sh` for the detailed check list; usually a missing package, a user-modified config (hash mismatch), or a missing executable.
- **Rollback** — if verification fails, the installer offers rollback; you can also restore a previous backup manually from `~/.dotfiles_backup/<timestamp>/`.

## Known limitations

- Only Void Linux is supported (`xbps-install`); other distros need `--allow-non-void` and are untested.
- Polybar runtime check needs a graphical session (`DISPLAY`); it is skipped in TTY.
- The screen-lock binding uses standard `i3lock` (no blur). `i3lock --blur` requires `i3lock-color`; install it manually if you want blur.

## License

MIT
