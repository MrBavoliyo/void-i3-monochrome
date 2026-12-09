#!/usr/bin/env bash
# Launch Polybar (Berserk Monochrome)
export PATH="$HOME/.local/bin:$PATH"
exec polybar -c "$HOME/.config/polybar/config.ini" main
