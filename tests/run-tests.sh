#!/usr/bin/env bash
#==========================================================
#  24-scenario test suite — temp HOME, mocked commands
#  Run: ./tests/run-tests.sh
#==========================================================
set -uo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/void-i3-tests.XXXXXX")"
declare -a TEST_DIRS=()
PASS=0
FAIL=0
FAILED_TESTS=()

cleanup() {
    for d in "${TEST_DIRS[@]}"; do rm -rf "$d"; done
    rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

make_bin() {
    local bin="$1"
    mkdir -p "$bin"

    # xbps-install: succeed unless FORCE_FAIL_PKG set and matches
    cat > "$bin/xbps-install" <<'STUB'
#!/usr/bin/env bash
if [[ -n "${FORCE_FAIL_PKG:-}" ]]; then
    for a in "$@"; do
        [[ "$a" == "$FORCE_FAIL_PKG" ]] && { echo "simulated failure for $a" >&2; exit 1; }
    done
fi
echo "install ok: $*"
STUB

    # xbps-query: "-p pkgver <pkg>" -> version; else exit 0
    cat > "$bin/xbps-query" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do
    if [[ "$a" == *pkgver* || "$a" != "-p" ]]; then :; fi
done
# parse: -p pkgver <pkg>
last="${@: -1}"
if [[ "$1" == "-p" && "$2" == "pkgver" ]]; then
    echo "1.2.3-1"
    exit 0
fi
exit 0
STUB

    # sudo: pass-through (no root)
    cat > "$bin/sudo" <<'STUB'
#!/usr/bin/env bash
exec "$@"
STUB

    # ping: succeed
    cat > "$bin/ping" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB

    # i3 -C: succeed
    cat > "$bin/i3" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB

    # polybar: succeed when called with a config (runtime would hang; stub short-circuits)
    cat > "$bin/polybar" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB

    # fc-match: always resolves to a nerd font
    cat > "$bin/fc-match" <<'STUB'
#!/usr/bin/env bash
echo "fakeNerdFont-Regular.ttf: \"JetBrainsMono Nerd Font\""
STUB

    chmod +x "$bin"/*
}

new_case() {
    local name="$1"
    local dir
    dir="$TEST_ROOT/$name"
    mkdir -p "$dir/HOME" "$dir/bin"
    TEST_DIRS+=("$dir")
    make_bin "$dir/bin"
    export HOME="$dir/HOME"
    export PATH="$dir/bin:$PATH"
    export FORCE_FAIL_PKG=""
    export DISPLAY=""
    # real HOME is preserved via stub HOME; ensure tests cannot touch the real host
    unset XDG_RUNTIME_DIR 2>/dev/null || true
    export TEST_BIN="$dir/bin"
}

finish_case() {
    unset HOME_PATH 2>/dev/null || true
    export HOME="${ORIG_HOME}"
    export PATH="${ORIG_PATH}"
}

run_install() {
    cd "$REPO_DIR" || exit 1
    HOME="$HOME" PATH="$PATH" ./install.sh "$@"
}

check_rc() {
    local rc="$1" want="$2" desc="$3"
    if [[ "$rc" == "$want" ]]; then
        PASS=$((PASS+1)); echo "[PASS] $desc"
    else
        FAIL=$((FAIL+1)); echo "[FAIL] $desc (got rc=$rc, want rc=$want)"; FAILED_TESTS+=("$desc")
    fi
}

check_file_exists() {
    local f="$1" desc="$2"
    if [[ -e "$f" || -L "$f" ]]; then PASS=$((PASS+1)); echo "[PASS] $desc";
    else FAIL=$((FAIL+1)); echo "[FAIL] $desc (missing: $f)"; FAILED_TESTS+=("$desc"); fi
}

check_file_absent() {
    local f="$1" desc="$2"
    if [[ ! -e "$f" && ! -L "$f" ]]; then PASS=$((PASS+1)); echo "[PASS] $desc";
    else FAIL=$((FAIL+1)); echo "[FAIL] $desc (should be absent: $f)"; FAILED_TESTS+=("$desc"); fi
}

check_grep() {
    local f="$1" pat="$2" desc="$3"
    if [[ -f "$f" ]] && grep -qF "$pat" "$f"; then PASS=$((PASS+1)); echo "[PASS] $desc";
    else FAIL=$((FAIL+1)); echo "[FAIL] $desc (grep '$pat' in $f failed)"; FAILED_TESTS+=("$desc"); fi
}

check_symlink() {
    local f="$1" desc="$2"
    if [[ -L "$f" ]]; then PASS=$((PASS+1)); echo "[PASS] $desc";
    else FAIL=$((FAIL+1)); echo "[FAIL] $desc (not a symlink: $f)"; FAILED_TESTS+=("$desc"); fi
}

ORIG_HOME="$HOME"
ORIG_PATH="$PATH"

# ---------------------------------------------------------------
echo "== scenario 1: --help prints usage"
new_case 01
OUT="$(run_install --help)"; check_rc "$?" 0 "help exits 0"
[[ "$OUT" == *"Usage:"* ]] && { PASS=$((PASS+1)); echo "[PASS] help mentions Usage"; } || { FAIL=$((FAIL+1)); echo "[FAIL] help mentions Usage"; FAILED_TESTS+=("help mentions Usage"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 2: --version prints version"
new_case 02
OUT="$(run_install --version)"; check_rc "$?" 0 "version exits 0"
[[ "$OUT" == "v2.2.0" ]] && { PASS=$((PASS+1)); echo "[PASS] version is v2.2.0"; } || { FAIL=$((FAIL+1)); echo "[FAIL] version is v2.2.0 (got '$OUT')"; FAILED_TESTS+=("version is v2.2.0"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 3: unknown arg exits non-zero"
new_case 03
run_install --bogus-flag >/dev/null 2>&1; check_rc "$?" 1 "unknown arg fails"
finish_case

# ---------------------------------------------------------------
echo "== scenario 4: invalid mode exits non-zero"
new_case 04
run_install --mode=bogus >/dev/null 2>&1; check_rc "$?" 1 "invalid mode fails"
finish_case

# ---------------------------------------------------------------
echo "== scenario 5: dry-run does not create state dir"
new_case 05
run_install --dry-run --yes >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "dry-run exits 0"
check_file_absent "$HOME/.local/state/void-i3-monochrome" "dry-run creates no state dir"
finish_case

# ---------------------------------------------------------------
echo "== scenario 6: dry-run does not create lock file"
new_case 06
run_install --dry-run --yes >/dev/null 2>&1
check_file_absent "$HOME/.local/state/void-i3-monochrome/install.lock" "dry-run creates no lock file"
finish_case

# ---------------------------------------------------------------
echo "== scenario 7: dry-run does not create backup dir"
new_case 07
run_install --dry-run --yes >/dev/null 2>&1
check_file_absent "$HOME/.dotfiles_backup" "dry-run creates no backup dir"
finish_case

# ---------------------------------------------------------------
echo "== scenario 8: dry-run changes nothing"
new_case 08
run_install --dry-run --yes >/dev/null 2>&1
check_file_absent "$HOME/.config/i3/config" "dry-run leaves no i3 config"
check_file_absent "$HOME/.xinitrc" "dry-run leaves no .xinitrc"
check_file_absent "$HOME/.zshrc" "dry-run leaves no .zshrc"
finish_case

# ---------------------------------------------------------------
echo "== scenario 9: copy mode places i3 config"
new_case 09
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "copy install exits 0"
check_file_exists "$HOME/.config/i3/config" "i3 config placed"
finish_case

# ---------------------------------------------------------------
echo "== scenario 10: copy mode places wallpaper"
new_case 10
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
check_file_exists "$HOME/wallpapers/berserk.png" "wallpaper placed"
finish_case

# ---------------------------------------------------------------
echo "== scenario 11: copy mode places .zshrc and .xinitrc"
new_case 11
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
check_file_exists "$HOME/.zshrc" ".zshrc placed"
check_file_exists "$HOME/.xinitrc" ".xinitrc placed"
finish_case

# ---------------------------------------------------------------
echo "== scenario 12: .xinitrc execs i3 and is executable"
new_case 12
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
check_grep "$HOME/.xinitrc" "exec i3" ".xinitrc execs i3"
[[ -x "$HOME/.xinitrc" ]] && { PASS=$((PASS+1)); echo "[PASS] .xinitrc is executable"; } || { FAIL=$((FAIL+1)); echo "[FAIL] .xinitrc executable"; FAILED_TESTS+=(".xinitrc executable"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 13: backup created and restored on re-install"
new_case 13
mkdir -p "$HOME/.config/i3"
echo "user's own config" > "$HOME/.config/i3/config"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
BAK="$(find "$HOME/.dotfiles_backup" -type f -path '*.config/i3/config' 2>/dev/null | head -1)"
[[ -n "$BAK" ]] && { PASS=$((PASS+1)); echo "[PASS] i3 config backed up"; } || { FAIL=$((FAIL+1)); echo "[FAIL] i3 config backed up"; FAILED_TESTS+=("i3 config backed up"); }
grep -q "user's own config" "$BAK" && { PASS=$((PASS+1)); echo "[PASS] backup contains user's original config"; } || { FAIL=$((FAIL+1)); echo "[FAIL] backup contains user's config"; FAILED_TESTS+=("backup content"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 14: symlink mode creates symlink"
new_case 14
run_install --symlink --yes --no-verify --allow-non-void --allow-non-void >/dev/null 2>&1
check_symlink "$HOME/.config/i3/config" "symlink mode creates symlink"
finish_case

# ---------------------------------------------------------------
echo "== scenario 15: state manifest created and marked complete"
new_case 15
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
check_file_exists "$STATE" "state manifest exists"
grep -q $'^complete\tyes$' "$STATE" 2>/dev/null && { PASS=$((PASS+1)); echo "[PASS] manifest marked complete"; } || { FAIL=$((FAIL+1)); echo "[FAIL] manifest marked complete"; FAILED_TESTS+=("manifest complete"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 16: manifest records deployed files"
new_case 16
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
N="$(grep -c $'^deployed\t' "$STATE" 2>/dev/null || echo 0)"
[[ "$N" -ge 3 ]] && { PASS=$((PASS+1)); echo "[PASS] manifest records $N deployed files"; } || { FAIL=$((FAIL+1)); echo "[FAIL] manifest records deployed files (got $N)"; FAILED_TESTS+=("manifest deployed count"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 17: verify passes when env is good"
new_case 17
run_install --yes --allow-non-void >/dev/null 2>&1
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "verify passes in good env"
finish_case

# ---------------------------------------------------------------
echo "== scenario 18: verify fails when a package is missing"
new_case 18
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
# simulate missing package by making xbps-query fail for one pkg
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1 # env still good; confirm still passes
# now make xbps-query fail for polybar
cat > "$TEST_BIN/xbps-query" <<'STUB'
#!/usr/bin/env bash
echo "not installed" >&2
exit 1
STUB
chmod +x "$TEST_BIN/xbps-query"
HOME="$HOME" PATH="$TEST_BIN:$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "verify fails when package missing"
finish_case

# ---------------------------------------------------------------
echo "== scenario 19: verify fails when config missing"
new_case 19
# empty HOME: no configs
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "verify fails when configs missing"
finish_case

# ---------------------------------------------------------------
echo "== scenario 20: verify skips polybar runtime check in TTY"
new_case 20
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
OUT="$(HOME="$HOME" PATH="$PATH" DISPLAY="" "$REPO_DIR/verify.sh" 2>&1)"
[[ "$OUT" == *"skipped"* ]] && { PASS=$((PASS+1)); echo "[PASS] polybar runtime check skipped in TTY"; } || { FAIL=$((FAIL+1)); echo "[FAIL] TTY skip message"; FAILED_TESTS+=("TTY polybar skip"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 21: uninstall removes state-managed files and restores backup"
new_case 21
mkdir -p "$HOME/.config/i3"
echo "user's own config" > "$HOME/.config/i3/config"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
[[ -f "$HOME/.config/i3/config" ]] && grep -q "Berserk Monochrome" "$HOME/.config/i3/config" && echo "(installed config is the repo's)"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "uninstall exits 0"
# after uninstall: backed-up user config should be restored
[[ -f "$HOME/.config/i3/config" ]] && grep -q "user's own config" "$HOME/.config/i3/config" && { PASS=$((PASS+1)); echo "[PASS] backup restored"; } || { FAIL=$((FAIL+1)); echo "[FAIL] backup restored"; FAILED_TESTS+=("backup restored"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 22: uninstall --dry-run changes nothing"
new_case 22
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --dry-run --yes >/dev/null 2>&1
check_file_exists "$HOME/.config/i3/config" "uninstall --dry-run leaves config"
finish_case

# ---------------------------------------------------------------
echo "== scenario 23: install succeeds with all mocks"
new_case 23
run_install --yes --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "install exits 0 with mocked env"
finish_case

# ---------------------------------------------------------------
echo "== scenario 24: rollback on package failure restores backup"
new_case 24
mkdir -p "$HOME/.config/i3"
echo "user's own config" > "$HOME/.config/i3/config"
export FORCE_FAIL_PKG="i3"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "install fails when package fails"
[[ -f "$HOME/.config/i3/config" ]] && grep -q "user's own config" "$HOME/.config/i3/config" && { PASS=$((PASS+1)); echo "[PASS] rollback restored original config"; } || { FAIL=$((FAIL+1)); echo "[FAIL] rollback restored original config"; FAILED_TESTS+=("rollback restores backup"); }
check_file_absent "$HOME/.local/state/void-i3-monochrome/manifest.tsv" "state manifest removed after rollback"
finish_case

# ---------------------------------------------------------------
echo
echo "=================================================="
echo "  RESULTS: $PASS passed, $FAIL failed"
echo "=================================================="
for t in "${FAILED_TESTS[@]}"; do echo "  - $t"; done
[[ "$FAIL" -eq 0 ]] && exit 0 || exit 1
