#!/usr/bin/env bash
#==========================================================
#  Central XBPS manifest — single source of truth.
#  Sourced by install.sh, verify.sh and uninstall.sh.
#  Categories:
#    PACKAGES_REQUIRED   — always installed (core desktop)
#    PACKAGES_OPTIONAL   — optional extras (prompt/flagged)
#    PACKAGES_HARDWARE   — hardware-specific (Intel/libinput)
#    PACKAGES_BUILD      — only needed to build polybar from source
#  Nothing in PACKAGES_BUILD is ever installed by default.
#==========================================================

# Names verified against Void Linux repositories (xbps).
PACKAGES_REQUIRED=(
    i3
    polybar
    rofi
    alacritty
    feh
    picom
    fontconfig
    nerd-fonts
    xset
    zsh
    bat
    neovim
    dunst
    pamixer
    gnome-calculator
    i3lock
    dex
    xinit
    dbus
    elogind
    xorg-minimal
    xauth
    mesa-dri
    xf86-input-libinput
)

# Optional extras — installed only with --with-optional.
PACKAGES_OPTIONAL=(
    zathura
    zathura-pdf-mupdf
    fastfetch
)

# Hardware-specific — installed only with --with-hardware.
PACKAGES_HARDWARE=(
    xf86-video-intel
)

# Audio stack (PipeWire + WirePlumber session manager).
# Installed only with --with-audio; never installed by default because
# the audio stack may conflict with an existing one.
AUDIO_PACKAGES=(
    pipewire
    wireplumber
)

# Build-from-source dependencies — never installed by default.
PACKAGES_BUILD=(
    jsoncpp-devel
    libpulse-devel
    alsa-lib-devel
    libiw-devel
    libmpdclient-devel
)

audio_packages() {
    printf '%s\n' "${AUDIO_PACKAGES[@]}"
}

# All names a complete install (required+optional+hardware) may hold,
# used for uninstall/removal and verification.
all_packages() {
    printf '%s\n' "${PACKAGES_REQUIRED[@]}" "${PACKAGES_OPTIONAL[@]}" "${PACKAGES_HARDWARE[@]}"
}

packages_for() {
    local category="$1"
    case "$category" in
        required)   printf '%s\n' "${PACKAGES_REQUIRED[@]}" ;;
        optional)   printf '%s\n' "${PACKAGES_OPTIONAL[@]}" ;;
        hardware)   printf '%s\n' "${PACKAGES_HARDWARE[@]}" ;;
        build)      printf '%s\n' "${PACKAGES_BUILD[@]}" ;;
        *)          return 2 ;;
    esac
}
