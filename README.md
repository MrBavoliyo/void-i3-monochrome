# Berserk Monochrome — Void Linux i3 Setup

![License: MIT](https://img.shields.io/badge/License-MIT-black?style=flat-square)
![Platform](https://img.shields.io/badge/platform-Void%20Linux-black?style=flat-square)

A strict black/white/grey (`#000000` / `#ffffff` / `#333333`) i3 desktop for Void Linux, inspired by the monochrome aesthetic of the Berserk manga — without reproducing copyrighted panels. The wallpaper is an original ink-style illustration.

## Features

- **i3** — tiling window manager, monochrome gaps/borders, feh wallpaper background
- **Polybar** — bar with workspaces, weather, update check, kernel version, systray
- **Alacritty** — terminal with JetBrains Mono Nerd Font
- **Rofi** — application launcher / window switcher
- **feh** — wallpaper management (`feh --bg-fill`)
- **Picom** — compositor/blur
- **Zathura** — PDF viewer (mupdf backend)
- **Neovim** — editor
- **zsh** — clean zsh config (no powerlevel10k)
- X session via `xinitrc` (`exec i3`)

## Installation (Void Linux)

```bash
git clone <this-repo> ~/void-i3-monochrome
cd ~/void-i3-monochrome
./install.sh
```

The installer will:

1. Verify you're on Void Linux (and not root)
2. Offer **copy** or **symlink** placement (default: copy; non-interactive → copy)
3. Install packages via `xbps-install -S -y` (with per-package fallback)
4. Back up existing configs to `~/.dotfiles_backup/<timestamp>/`
5. Place dotfiles, write `~/.xinitrc`, and enable services (`dbus`, `elogind`, `NetworkManager`, `alsa`, `pulseaudio`)

Preview without changing anything:

```bash
./install.sh --dry-run
./install.sh --dry-run --mode=symlink
```

Requires a Void Linux system with Xorg. Real installation needs sudo rights for `xbps-install` and `/var/service` symlinks.

## What's excluded

No pywal, no Arch/yay/pacman, no powerlevel10k — intentionally.

## Wallpaper

`wallpapers/berserk.png` is an original black-and-white ink-style illustration (mountain silhouette, sword, ink splatter) generated for this repo. It is not a reproduction of any Berserk manga panel. Replace it with your own image if you want.

## License

MIT — see [LICENSE](LICENSE).
