#!/usr/bin/env bash
# Launch Polybar (Berserk Monochrome)
# Kills any existing instance first so repeated launches don't stack.
export PATH="$HOME/.local/bin:$PATH"
pkill -x polybar 2>/dev/null || true
sleep 0.5
exec polybar -c "$HOME/.config/polybar/config.ini" main
