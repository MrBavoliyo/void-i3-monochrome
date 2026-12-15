# Customization

Every component of the desktop is a payload directory in this repository.
Edit the file, re-run `./install.sh`, and the change is redeployed —
targets whose content hash still matches the manifest are skipped, so
redeploys are cheap and only touch what changed.

This guide covers what each file controls and the knobs worth knowing.

## i3 — window manager

**File:** [`i3/.config/i3/config`](../i3/.config/i3/config)

| What to change | Where |
|---|---|
| Monochrome palette | `client.focused` / `client.focused_inactive` / `client.unfocused` / `client.urgent` / `client.placeholder` / `client.background` — currently `#000000`, `#ffffff`, `#333333`, `#888888` |
| Gaps | `gaps inner 6` / `gaps outer 2` / `smart_gaps on` at the bottom of the file |
| Window borders | `for_window [class="..."] border ...` rules (1px default, none for librewolf/firefox) |
| Floating windows | `for_window [class="mpv"/"imv"/"zenity"]` and `[title="Calculator"/"Timer"]` rules |
| Wallpaper | The `exec_always` feh line; falls back to `xsetroot -solid "#000000"` when feh or the wallpaper is absent |
| Autostart daemons | The guarded `exec` lines for polybar, picom, dunst, xset |
| Keybindings | See [KEYBINDINGS.md](KEYBINDINGS.md) |

Note: **dunst and picom have no payload config** — they are installed as
packages and started by i3 with their upstream defaults (pgrep-guarded).
Add `dunst/.config/dunst/dunstrc` and `picom/.config/picom/picom.conf`
payloads if you want to customise them.

## Polybar — the bar

**Files:** [`polybar/.config/polybar/config.ini`](../polybar/.config/polybar/config.ini),
[`polybar/.config/polybar/launch.sh`](../polybar/.config/polybar/launch.sh)

The bar layout is fixed: `modules-left = i3`, `modules-center = date`,
`modules-right = ${env:RIGHT_MODULES:cpu memory battery network}`.
Everything on the right is driven by environment variables that
`launch.sh` detects at bar start:

| Variable | Purpose | Default behaviour when unset |
|---|---|---|
| `RIGHT_MODULES` | Which right-side modules to show | `cpu memory` plus `battery`/`network` only when detected |
| `BATTERY_NAME` | Power-supply device for the battery module | First `BAT*` under `/sys/class/power_supply` |
| `ADAPTER_NAME` | Charging adapter device | First `AC*`/`ADP*` entry |
| `NET_IFACE` | Network interface for the network module | First wireless interface, else first physical one (virtual interfaces skipped) |
| `WLAN_IFACE` | Legacy override for the network interface | Honoured when `NET_IFACE` is unset |
| `HOST_SYSFS` | Override `/sys` (used by the test suite) | `/sys` |
| `MONITOR` | Pin the bar to one monitor | All monitors (`${env:MONITOR:}`) |

Pre-set variables win over detection, so you can override anything from
your shell or the i3 config. `launch.sh` is single-instance guarded
(exclusive `flock` + PID file with process-identity check), so i3 reloads
never stack bars, and it exits silently when polybar is not installed.

The bar palette lives in the `[colors]` section of `config.ini`
(`#000000` background, `#ffffff` foreground, `#333333` secondary).
Font: JetBrainsMono Nerd Font at 10px.

## Rofi — launcher and window switcher

**File:** [`rofi/.config/rofi/config.rasi`](../rofi/.config/rofi/config.rasi)

- Window: 640px wide, black background, 1px grey (`#333333`) border, no radius, transparent inner backgrounds.
- Listview: 8 visible lines, single column, fixed height.
- Palette: `bg #000000`, `fg #ffffff`, `grey #333333`, placeholder `#888888`.
- Font: JetBrainsMono Nerd Font, monospace 12.

Two rofi modes are bound in i3: `Mod`+`Space` → `rofi -show drun`
(app launcher), `Mod`+`q` → `rofi -show window` (window switcher).

## Alacritty — terminal

**File:** [`alacritty/.config/alacritty/alacritty.toml`](../alacritty/.config/alacritty/alacritty.toml)

| Setting | Value |
|---|---|
| Font | JetBrainsMono Nerd Font, size 12 |
| Window opacity | `0.9` (with `dynamic_padding = true`) |
| Initial size | 100 columns × 30 lines |
| Colours | Black background, white foreground; inverted selection and cursor |
| Scrolling | 10 000 lines of history |
| Cursor | Underline, hollow when unfocused |
| Mouse | Middle-click pastes the selection; hidden while typing |

## Zsh — shell

**File:** [`zsh/.zshrc`](../zsh/.zshrc)

- Prompt: `[user@host]:/path$` in white/grey, right prompt shows the clock (`%F{white}[%F{grey}%n@%m...`).
- Aliases: `cat` → `bat`, `neofetch` → `fastfetch`, `ll` → `ls -lah`, `zreload` → reload zsh, `nv` → nvim.
- `EDITOR=nvim`, `BROWSER=firefox` (env-overridable).
- Secure `compinit` (no `compinit -u` fallback), emacs keybinds.

## Wallpaper

**File:** [`wallpapers/berserk.png`](../wallpapers/berserk.png) — the
original ink-style illustration. i3 sets it with `feh --bg-fill`; when
feh or the file is absent, the root window falls back to solid black.
Replace the PNG to change the wallpaper; keep the filename or update the
`exec_always` line in the i3 config to match.

## Package set

**File:** [`lib/manifest.sh`](../lib/manifest.sh) — the single source of
truth for what gets installed:

| Category | Installed when | Contents |
|---|---|---|
| `PACKAGES_REQUIRED` | Always | i3, polybar, rofi, alacritty, feh, picom, dunst, zsh, neovim, bat, nerd-fonts, fontconfig, xset, pamixer, gnome-calculator, i3lock, dex, xinit, dbus, elogind, xorg-minimal, xauth, mesa-dri, xf86-input-libinput |
| `PACKAGES_OPTIONAL` | `--with-optional` | zathura, zathura-pdf-mupdf, fastfetch |
| `PACKAGES_HARDWARE` | `--with-hardware` | xf86-video-intel (Intel) |
| `AUDIO_PACKAGES` | `--with-audio` | pipewire, wireplumber |
| `PACKAGES_BUILD` | Never by default | Build deps for polybar from source |

Add or remove entries here to change the default package set, then
re-run the installer.

## After editing

```bash
./install.sh          # redeploy — unchanged targets are skipped
./verify.sh           # confirm packages, hashes, modes and syntax
bash tests/run-tests.sh   # run the test suite
```
