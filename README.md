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
- X session via `xinitrc` (`exec i3`)

## Architecture

```
lib/manifest.sh   — central XBPS manifest (required / optional / hardware / build)
lib/common.sh     — logging, colors, dry-run, state-dir constants
lib/state.sh      — installation-state manifest (~/.local/state/void-i3-monochrome/manifest.tsv)
install.sh        — transactional installer (preflight → lock → resolve → install →
                    backup → deploy → services → verify → mark complete, with rollback)
verify.sh         — post-install verification (reuses the central manifest)
uninstall.sh      — state-aware uninstaller (removes deployed files, restores backups)
tests/run-tests.sh — 24-scenario test suite (temp HOME, mocked commands)
```

State lives at `~/.local/state/void-i3-monochrome/` with a `manifest.tsv` (mode, backup dir, deployed paths + SHA-256 hashes, completion flag) and a timestamped `install.log`.

## Installation (Void Linux)

```bash
git clone <this-repo> ~/void-i3-monochrome
cd ~/void-i3-monochrome
./install.sh
```

The installer will:

1. Check the OS (Void), non-root user, network and disk space
2. Acquire a lock (`~/.local/state/void-i3-monochrome/install.lock`)
3. Resolve and install the required packages via `xbps-install -S -y` (per-package fallback)
4. Back up existing configs to `~/.dotfiles_backup/<timestamp>/` (`cp -a`, unique dirs, no overwrite of prior backups)
5. Deploy payloads (copy or symlink mode; recursive)
6. Write `~/.xinitrc` (`exec i3`)
7. Enable services (`dbus`, `elogind`, `NetworkManager`, `alsa`, `pulseaudio`) — symlink only if missing, never force-overwrite
8. Hash + record deployed files in the state manifest, mark complete
9. Run verification; on failure offer rollback (restore backups, remove deployed files)

Options:

```bash
./install.sh --help
./install.sh --symlink          # symlink placement
./install.sh --dry-run          # read-only preview
./install.sh --with-optional    # zathura, zathura-pdf-mupdf, fastfetch
./install.sh --with-hardware    # xf86-video-intel, xf86-input-libinput
./install.sh --no-verify        # skip post-install verification
```

Requires a Void Linux system with Xorg and sudo rights for `xbps-install` and `/var/service` symlinks. HOME operations never use sudo.

## Verification

```bash
./verify.sh
```

Checks packages (via the central manifest), config placement, i3 config parse, polybar (runtime only when a `$DISPLAY` exists; otherwise a TTY-safe skip), font resolution, and the state manifest. TTY-safe: no graphical operations without an X server.

## Uninstall

```bash
./uninstall.sh           # removes configs, restores the latest recorded backups
./uninstall.sh --yes
./uninstall.sh --remove-packages   # also removes the packages from the manifest (exact names only)
```

The uninstaller reads the installation state manifest for precise removal, restores backups from the recorded backup directory, and never removes packages that are not in the manifest.

## Dry-run and logging

`--dry-run` never creates directories, files, locks or state — it only prints what would happen. Logs go to `~/.local/state/void-i3-monochrome/install.log` (timestamped).

## Tests

```bash
bash tests/run-tests.sh
```

Runs 24 scenarios in a temporary `$HOME` with mocked `xbps-install`/`xbps-query`/`sudo`/`ping`/`i3`/`polybar`/`fc-match`: help/version/arg validation, dry-run purity, copy vs symlink placement, backups, state manifest, verification pass/fail paths, TTY-safe polybar skip, uninstall and rollback. The dev host is never touched.

## Polybar network interface

The network module defaults to `wlan0`. Find the actual interface:

```bash
ip link
```

Then export `WLAN_IFACE=<name>` (e.g. `export WLAN_IFACE=wlp2s0`) or edit `interface = ${env:WLAN_IFACE:wlan0}` in `polybar/.config/polybar/config.ini` and restart polybar (`pkill -x polybar; ~/.config/polybar/launch.sh`).

## Troubleshooting

### Polybar is not showing

```bash
polybar -l info main
```

Typical causes: missing fonts (`nerd-fonts`), or a stale instance (`pkill -x polybar` then `launch.sh`). The config is in `~/.config/polybar/config.ini`.

### Keybindings are not working

```bash
i3 -C -c ~/.config/i3/config
```

### Screen is black / i3 doesn't start

Usually graphics drivers. Install `mesa-dri`; for Intel laptops, `xf86-video-intel` (use `./install.sh --with-hardware`).

## What's excluded

No pywal, no Arch/pacman, no powerlevel10k, no weather/update modules — intentionally.

## Wallpaper

`wallpapers/berserk.png` is an original black-and-white ink-style illustration. It is not a reproduction of any Berserk manga panel. Replace it with your own image if you want.

## License

MIT — see [LICENSE](LICENSE).
