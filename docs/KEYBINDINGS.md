# Keybindings

`Mod` is the Super/Windows key (`Mod4`). Every binding below exists in
[`i3/.config/i3/config`](../i3/.config/i3/config) — nothing is inherited
from i3 defaults beyond what is listed here.

## Essentials

| Binding | Action |
|---|---|
| `Mod` + `Enter` | Open a terminal (Alacritty) |
| `Mod` + `Space` | Application launcher (Rofi `drun`) |
| `Mod` + `q` | Window switcher (Rofi `window`) |
| `Mod` + `c` | Kill the focused window |
| `Mod` + `Shift` + `e` | Exit i3 (confirmation via `i3-nagbar`) |

## Focus and movement

| Binding | Action |
|---|---|
| `Mod` + arrow keys | Focus window in that direction |
| `Mod` + `Shift` + arrow keys | Move the focused window in that direction |
| `Mod` + `d` | Toggle focus between parent and child containers |
| `Mod` + `a` | Focus the parent container |
| `Mod` + `h` | Split horizontally |
| `Mod` + `v` | Split vertically |
| `Mod` + `t` | Toggle split direction |
| `Mod` + `f` | Toggle fullscreen |
| `Mod` + `Shift` + `Space` | Toggle floating mode |

## Workspaces

Workspaces are numbered `1`–`10`.

| Binding | Action |
|---|---|
| `Mod` + `1` … `Mod` + `0` | Switch to workspace |
| `Mod` + `Shift` + `1` … `Mod` + `Shift` + `0` | Move the container to workspace |

Workspace 1 launches a terminal automatically on i3 start.

## Resize mode

| Binding | Action |
|---|---|
| `Mod` + `r` | Enter resize mode |
| Arrow keys (in resize mode) | Resize by 5 px or 5 ppt |
| `Return` / `Escape` / `Mod` + `r` | Leave resize mode |

## Session and power

| Binding | Action |
|---|---|
| `Mod` + `Shift` + `c` | Reload i3 config |
| `Mod` + `Shift` + `r` | Restart i3 (in-place) |
| `Mod` + `Shift` + `s` | Suspend (`loginctl suspend`) |
| `Mod` + `Shift` + `x` | Poweroff (`loginctl poweroff`) |
| `Mod` + `l` | Lock screen (`i3lock`) |
| `Mod` + `Shift` + `p` | Open calculator (`gnome-calculator`) |
| `Mod` + `Shift` + `e` | Exit i3 with confirmation |

Power and lock bindings are dependency-guarded (`command -v`): each
degrades silently when the tool is absent. Void runs `elogind`, so these
use `loginctl` — `systemctl` does not exist on Void.

## Volume keys

| Binding | Action |
|---|---|
| `XF86AudioRaiseVolume` | Volume up 3% (`pamixer`, falls back to `amixer`) |
| `XF86AudioLowerVolume` | Volume down 3% (`pamixer`, falls back to `amixer`) |
| `XF86AudioMute` | Mute/unmute (`pamixer`, falls back to `amixer`) |

The `pamixer` → `amixer` fallback keeps volume keys working on plain-ALSA
hosts with no PipeWire/PulseAudio server.

## Window rules and layout defaults

These are not keybindings, but they shape what the keys act on:

| Setting | Value |
|---|---|
| Border style | `border pixel 1` for all windows; `border none` for `librewolf` and `firefox` |
| Floating windows | `mpv`, `imv`, `zenity`, windows titled `Calculator` or `Timer` |
| Gaps | `inner 6`, `outer 2`, `smart_gaps on` |
| Edge borders | `hide_edge_borders both` |
| Floating modifier | `Mod` (drag with `Mod` + mouse) |
| Font | JetBrainsMono Nerd Font, monospace 10 |

## Autostart behaviour

Every autostart entry is dependency-guarded, so a missing tool never
breaks an i3 reload:

- **Polybar** — started via `launch.sh` (single-instance guarded by flock + PID file); silently skipped when polybar is absent.
- **Wallpaper** — `feh --bg-fill ~/wallpapers/berserk.png` when feh and the wallpaper exist; otherwise a solid black root window via `xsetroot`; silent when neither is present.
- **Picom / Dunst** — started only when not already running (`pgrep` guard), so i3 restarts never leave duplicates.
- **Screen blanking** — `xset -dpms`, `xset s off`, `xset s noblank` (guarded).
- **Workspace 1 terminal** — one Alacritty on workspace 1 at startup.
