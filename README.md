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

## Polybar network interface

The network module defaults to `wlan0`. To find your actual Wi-Fi interface name, run:

```bash
ip link
```

Then either set the override environment variable `WLAN_IFACE` (e.g. `export WLAN_IFACE=wlp2s0`) or edit `interface = ${env:WLAN_IFACE:wlan0}` in `polybar/.config/polybar/config.ini` and restart polybar.

## Troubleshooting

### Polybar is not showing

Run in a terminal:

```bash
polybar -l info main
```

This shows the exact error — usually a missing shared library (re-run the installer or `sudo xbps-install -f jsoncpp jsoncpp-devel polybar`) or a script permission issue (`chmod +x ~/.config/polybar/scripts/*`). Also check `/tmp/polybar.log`.

### Keybindings are not working

i3 may have fallen back to its default config. Verify yours loads:

```bash
i3 -C -c ~/.config/i3/config
```

A clean exit means the config parses.

### Screen is black / i3 doesn't start

Often a graphics driver issue. Install `mesa-dri` and, for older Intel laptops, `xf86-video-intel`, then try `startx` again.

## What's excluded

No pywal, no Arch/yay/pacman, no powerlevel10k — intentionally.

## Wallpaper

`wallpapers/berserk.png` is an original black-and-white ink-style illustration (mountain silhouette, sword, ink splatter) generated for this repo. It is not a reproduction of any Berserk manga panel. Replace it with your own image if you want.

## License

MIT — see [LICENSE](LICENSE).
