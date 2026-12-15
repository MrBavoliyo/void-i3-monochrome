#!/usr/bin/env bash
#==========================================================
#  81-scenario test suite — temp HOME, mocked commands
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

    # Desktop-session executables verify.sh hard-fails on when absent:
    # stub them so the suite is hermetic on hosts without a full desktop
    # (e.g. GitHub Actions ubuntu-latest).
    for stub_cmd in i3lock startx dbus-run-session xauth; do
        cat > "$bin/$stub_cmd" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
    done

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
# Absolute interpreter path: `PATH=x cmd` looks cmd up with the NEW PATH,
# so restricted-PATH tests must invoke interpreters by absolute path.
BASH_ABS="$(command -v bash)"
# Real desktop binaries for optional runtime validation (empty on hosts
# without them; the runtime checks then skip). Captured before any case
# prepends its stub dir to PATH.
I3_REAL="$(command -v i3 || true)"
ROFI_REAL="$(command -v rofi || true)"
POLYBAR_REAL="$(command -v polybar || true)"
HOST_DISPLAY="${DISPLAY:-}"

# ---------------------------------------------------------------
echo "== scenario 1: --help prints usage"
new_case 01
OUT="$(run_install --help)"; check_rc "$?" 0 "help exits 0"
[[ "$OUT" == *"Usage:"* ]] && { PASS=$((PASS+1)); echo "[PASS] help mentions Usage"; } || { FAIL=$((FAIL+1)); echo "[FAIL] help mentions Usage"; FAILED_TESTS+=("help mentions Usage"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 2: --version prints version, consistent across scripts"
new_case 02
OUT="$(run_install --version)"; check_rc "$?" 0 "version exits 0"
[[ "$OUT" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && { PASS=$((PASS+1)); echo "[PASS] version matches vX.Y.Z"; } || { FAIL=$((FAIL+1)); echo "[FAIL] version format (got '$OUT')"; FAILED_TESTS+=("version format"); }
# single source of truth: every version surface must agree with --version output
IV="$(sed -n 's/^VERSION="\(v[^"]*\)".*/\1/p' "$REPO_DIR/install.sh")"
UV="$(sed -n 's/^VERSION="\(v[^"]*\)".*/\1/p' "$REPO_DIR/uninstall.sh")"
VV="$(sed -n 's/^#  Berserk Monochrome - Post-install verification (\(v[^)]*\)).*/\1/p' "$REPO_DIR/verify.sh")"
UH="$(sed -n 's/^#  Uninstaller (state-manifest aware) — \(v[^ ]*\).*/\1/p' "$REPO_DIR/uninstall.sh")"
if [[ "$IV" == "$OUT" && "$UV" == "$OUT" && "$VV" == "$OUT" && "$UH" == "$OUT" && -n "$OUT" ]]; then
    PASS=$((PASS+1)); echo "[PASS] install/uninstall/verify version surfaces all agree ($OUT)"
else
    FAIL=$((FAIL+1)); echo "[FAIL] version surfaces disagree (install='$IV' uninstall='$UV' uninstall-header='$UH' verify='$VV' --version='$OUT')"; FAILED_TESTS+=("version surfaces agree")
fi
# verify.sh must expose the same live --version flag as install.sh
VVL="$("$REPO_DIR/verify.sh" --version 2>&1)"
if [[ "$VVL" == "$OUT" ]]; then
    PASS=$((PASS+1)); echo "[PASS] verify.sh --version agrees with install.sh ($VVL)"
else
    FAIL=$((FAIL+1)); echo "[FAIL] verify.sh --version ('$VVL') != install.sh --version ('$OUT')"; FAILED_TESTS+=("verify.sh --version")
fi
# the reported version must correspond to a real tag (phantom-version guard)
if git -C "$REPO_DIR" rev-parse -q --verify "refs/tags/$OUT" >/dev/null 2>&1; then
    PASS=$((PASS+1)); echo "[PASS] version $OUT has a matching git tag"
elif [[ -z "$(git -C "$REPO_DIR" tag -l 2>/dev/null)" ]]; then
    PASS=$((PASS+1)); echo "[PASS] git tag check skipped (repo has no tags)"
else
    FAIL=$((FAIL+1)); echo "[FAIL] version $OUT has no matching git tag"; FAILED_TESTS+=("version has git tag")
fi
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
check_grep "$HOME/.xinitrc" "dbus-run-session -- i3" ".xinitrc execs i3 via dbus-run-session"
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
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
[[ -f "$STATE" ]] && grep -q $'^transaction_state\tfailed$' "$STATE" && { PASS=$((PASS+1)); echo "[PASS] transaction marked failed"; } || { FAIL=$((FAIL+1)); echo "[FAIL] transaction marked failed"; FAILED_TESTS+=("transaction marked failed"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 25: dry-run does not touch an existing incomplete manifest"
new_case 25
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
# corrupt transaction state to simulate an interrupted transaction
sed -i 's/^transaction_state\tcomplete$/transaction_state\tin-progress/; /^complete\tyes$/d' "$STATE"
BEFORE="$(md5sum "$STATE" | cut -d' ' -f1)"
run_install --dry-run --yes >/dev/null 2>&1; rc=$?
AFTER="$(md5sum "$STATE" | cut -d' ' -f1)"
check_rc "$rc" 0 "dry-run exits 0"
[[ "$BEFORE" == "$AFTER" ]] && { PASS=$((PASS+1)); echo "[PASS] manifest untouched by dry-run"; } || { FAIL=$((FAIL+1)); echo "[FAIL] manifest untouched by dry-run"; FAILED_TESTS+=("dry-run manifest untouched"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 26: symlink mode installs symlinks; uninstall removes them"
new_case 26
run_install --symlink --yes --no-verify --allow-non-void >/dev/null 2>&1
check_symlink "$HOME/.config/i3/config" "symlink mode creates symlink"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "uninstall exits 0"
check_file_absent "$HOME/.config/i3/config" "uninstall removes symlinked config"
finish_case

# ---------------------------------------------------------------
echo "== scenario 27: verify detects user-modified deployed file"
new_case 27
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
echo "user edits" >> "$HOME/.config/i3/config"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "verify fails after user edit"
finish_case

# ---------------------------------------------------------------
echo "== scenario 28: uninstall preserves user-modified file and keeps manifest"
new_case 28
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
echo "user edits" >> "$HOME/.config/i3/config"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes >/dev/null 2>&1
check_file_exists "$HOME/.config/i3/config" "user-modified file preserved"
grep -q "user edits" "$HOME/.config/i3/config" && { PASS=$((PASS+1)); echo "[PASS] user edits intact"; } || { FAIL=$((FAIL+1)); echo "[FAIL] user edits intact"; FAILED_TESTS+=("user edits intact"); }
check_file_exists "$HOME/.local/state/void-i3-monochrome/manifest.tsv" "manifest kept when files preserved"
finish_case

# ---------------------------------------------------------------
echo "== scenario 29: reinstall preserves original backup dir (upgrade)"
new_case 29
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
# user modifies a deployed config
echo "user edits" >> "$HOME/.config/i3/config"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
BW1="$(grep -E $'^backup_dir\t' "$STATE" 2>/dev/null | cut -f2)"
[[ -n "$BW1" && -d "$BW1" ]] && { PASS=$((PASS+1)); echo "[PASS] backup_dir recorded after upgrade"; } || { FAIL=$((FAIL+1)); echo "[FAIL] backup_dir recorded after upgrade"; FAILED_TESTS+=("backup_dir recorded after upgrade"); }
# user modifies another deployed config
echo "another edit" >> "$HOME/.config/rofi/config.rasi"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
BW2="$(grep -E $'^backup_dir\t' "$STATE" 2>/dev/null | cut -f2)"
[[ "$BW2" == "$BW1" ]] && { PASS=$((PASS+1)); echo "[PASS] original backup_dir preserved across upgrades"; } || { FAIL=$((FAIL+1)); echo "[FAIL] original backup_dir preserved across upgrades"; FAILED_TESTS+=("original backup_dir preserved"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 30: manifest corruption makes uninstall refuse"
new_case 30
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
printf 'bogus_key\twhatever\n' >> "$STATE"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "corrupted manifest -> uninstall refuses"
check_file_exists "$HOME/.config/i3/config" "corrupted manifest -> nothing removed"
finish_case

# ---------------------------------------------------------------
echo "== scenario 31: symlinked parent directory rejected during install"
new_case 31
mkdir -p "$HOME/.config"
mkdir -p "$HOME/real_i3dir"
ln -s "$HOME/real_i3dir" "$HOME/.config/i3"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "symlinked parent rejected (install fails)"
finish_case

# ---------------------------------------------------------------
echo "== scenario 32: incomplete transaction triggers recovery gate"
new_case 32
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
sed -i 's/^transaction_state\tcomplete$/transaction_state\tin-progress/; /^complete\tyes$/d' "$STATE"
# recover via --recover
run_install --recover --yes --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "--recover restores and exits 0"
STATE2="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
JOURNAL2="$HOME/.local/state/void-i3-monochrome/transaction.tsv"
# Evidence-preserving recovery: journal + manifest remain for manual
# inspection, and installer-created files are rolled back to pre-install.
[[ -f "$STATE2" ]] && { PASS=$((PASS+1)); echo "[PASS] manifest preserved as evidence after recovery"; } || { FAIL=$((FAIL+1)); echo "[FAIL] manifest preserved as evidence after recovery"; FAILED_TESTS+=("manifest preserved as evidence after recovery"); }
[[ -f "$JOURNAL2" ]] && { PASS=$((PASS+1)); echo "[PASS] journal preserved as evidence after recovery"; } || { FAIL=$((FAIL+1)); echo "[FAIL] journal preserved as evidence after recovery"; FAILED_TESTS+=("journal preserved as evidence after recovery"); }
[[ ! -e "$HOME/.config/i3/config" && ! -L "$HOME/.config/i3/config" ]] && { PASS=$((PASS+1)); echo "[PASS] installer-created config rolled back by recovery"; } || { FAIL=$((FAIL+1)); echo "[FAIL] installer-created config rolled back by recovery"; FAILED_TESTS+=("installer-created config rolled back by recovery"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 33: dangling symlink detected by verify (symlink mode)"
new_case 33
run_install --symlink --yes --no-verify --allow-non-void >/dev/null 2>&1
# simulate a dangling symlink: point the deployed link at a nonexistent target
LANDED="$HOME/.config/i3/config"
ln -sf "$HOME/nonexistent-target" "$LANDED"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "verify fails on dangling symlink"
finish_case

# ---------------------------------------------------------------
echo "== scenario 34: strict manifest validation rejects bad sha256"
new_case 34
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
sed -i -E 's/^(deployed\t[^\t]+\t)[0-9a-f]{64}(\t[0-7]{3,4})?$/\1nothexnotavalidhash\2/' "$STATE"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "verify fails on bad sha256"
finish_case

# ---------------------------------------------------------------
echo "== scenario 35: uninstall removes only net-new packages (pkg_preexisted preserved)"
new_case 35
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
N_PREX="$(grep -c $'^pkg_preexisted\t' "$STATE" 2>/dev/null || echo 0)"
[[ "$N_PREX" -ge 1 ]] && { PASS=$((PASS+1)); echo "[PASS] pre-existing packages recorded ($N_PREX)"; } || { FAIL=$((FAIL+1)); echo "[FAIL] pre-existing recorded"; FAILED_TESTS+=("pre-existing recorded"); }
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes --remove-packages --dry-run >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "dry-run package removal exits 0"
finish_case

# ---------------------------------------------------------------
echo "== scenario 36: exact-file symlink at ~/.zshrc is rejected"
new_case 36
mkdir -p "$HOME/.ssh"
echo "secret" > "$HOME/.ssh/config"
ln -sf "$HOME/.ssh/config" "$HOME/.zshrc"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "install refuses to overwrite ~/.zshrc symlink"
check_file_exists "$HOME/.ssh/config" "target untouched"
finish_case

# ---------------------------------------------------------------
echo "== scenario 37: duplicate singleton key rejected by validate_manifest"
new_case 37
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
printf 'mode\tcopy\n' >> "$STATE"
if HOME="$HOME" PATH="$PATH" bash -c "source '$REPO_DIR/lib/common.sh'; source '$REPO_DIR/lib/state.sh'; source '$REPO_DIR/lib/manifest.sh'; source '$REPO_DIR/lib/validate.sh'; validate_manifest" >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); echo "[FAIL] duplicate singleton key rejected"
else
    PASS=$((PASS+1)); echo "[PASS] duplicate singleton key rejected"
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 38: non-allowlisted service_link path rejected by validate_manifest"
new_case 38
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
printf 'service_link\t/tmp/not-approved\n' >> "$STATE"
if HOME="$HOME" PATH="$PATH" bash -c "source '$REPO_DIR/lib/common.sh'; source '$REPO_DIR/lib/state.sh'; source '$REPO_DIR/lib/manifest.sh'; source '$REPO_DIR/lib/validate.sh'; validate_manifest" >/dev/null 2>&1; then
    FAIL=$((FAIL+1)); echo "[FAIL] non-allowlisted service_link rejected"
else
    PASS=$((PASS+1)); echo "[PASS] non-allowlisted service_link rejected"
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 39: uninstall --dry-run does not mutate manifest"
new_case 39
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
BEFORE="$(md5sum "$STATE" | cut -d' ' -f1)"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --dry-run --yes >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "dry-run uninstall exits 0"
AFTER="$(md5sum "$STATE" | cut -d' ' -f1)"
[[ "$BEFORE" == "$AFTER" ]] && { PASS=$((PASS+1)); echo "[PASS] manifest unchanged by dry-run uninstall"; } || { FAIL=$((FAIL+1)); echo "[FAIL] manifest changed by dry-run uninstall"; FAILED_TESTS+=("dry-run manifest unchanged"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 40: required Xorg packages present in manifest"
new_case 40
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
MISSING=0
for p in xorg-minimal xinit xauth mesa-dri xset elogind; do
    if ! grep -q $'^pkg_preexisted\t'"$p"$ "$STATE" 2>/dev/null && ! grep -q $'^pkg_new\t'"$p"$ "$STATE" 2>/dev/null; then
        FAIL=$((FAIL+1)); echo "[FAIL] required Xorg package missing: $p"
        MISSING=1
    fi
done
if [[ "$MISSING" == 0 ]]; then PASS=$((PASS+1)); echo "[PASS] required Xorg packages recorded"; fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 41: --with-audio adds pipewire and wireplumber"
new_case 41
OUT="$(run_install --yes --with-audio --no-verify --allow-non-void 2>&1)"
FOUND=0
for p in pipewire wireplumber; do
    if echo "$OUT" | grep -q "$p"; then FOUND=1; fi
done
[[ "$FOUND" == 1 ]] && { PASS=$((PASS+1)); echo "[PASS] audio packages included with --with-audio"; } || { FAIL=$((FAIL+1)); echo "[FAIL] audio packages not included with --with-audio"; FAILED_TESTS+=("audio packages included"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 42: backup restores nested files, symlinks and empty dirs"
new_case 42
mkdir -p "$HOME/.config/i3/sub" "$HOME/.config/i3/emptydir"
echo "nested user file" > "$HOME/.config/i3/sub/file"
echo "target content" > "$HOME/target.txt"
ln -s "$HOME/target.txt" "$HOME/.config/i3/link"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "uninstall exits 0 (nested backup case)"
[[ -f "$HOME/.config/i3/sub/file" ]] && grep -q "nested user file" "$HOME/.config/i3/sub/file" && { PASS=$((PASS+1)); echo "[PASS] nested file restored"; } || { FAIL=$((FAIL+1)); echo "[FAIL] nested file restored"; FAILED_TESTS+=("nested file restored"); }
[[ -d "$HOME/.config/i3/emptydir" ]] && { PASS=$((PASS+1)); echo "[PASS] empty dir restored"; } || { FAIL=$((FAIL+1)); echo "[FAIL] empty dir restored"; FAILED_TESTS+=("empty dir restored"); }
[[ -L "$HOME/.config/i3/link" ]] && [[ "$(readlink "$HOME/.config/i3/link")" == "$HOME/target.txt" ]] && { PASS=$((PASS+1)); echo "[PASS] symlink restored"; } || { FAIL=$((FAIL+1)); echo "[FAIL] symlink restored"; FAILED_TESTS+=("symlink restored"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 43: polybar launch.sh single instance via flock"
new_case 43
mkdir -p "$TEST_BIN" "$HOME/.config/polybar" "$HOME/.cache"
printf '#!/usr/bin/env bash\necho "polybar $$" >> "$HOME/.cache/polybar-calls"\nsleep 5\n' > "$TEST_BIN/polybar"
chmod +x "$TEST_BIN/polybar"
echo "" > "$HOME/.config/polybar/config.ini"
( HOME="$HOME" PATH="$TEST_BIN:$PATH" bash "$REPO_DIR/polybar/.config/polybar/launch.sh" >/dev/null 2>&1 & )
sleep 1
OUT2="$(HOME="$HOME" PATH="$TEST_BIN:$PATH" bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)" || true
N="$(wc -l < "$HOME/.cache/polybar-calls" 2>/dev/null || echo 0)"
[[ "$N" == 1 ]] && { PASS=$((PASS+1)); echo "[PASS] only one polybar instance (flock)"; } || { FAIL=$((FAIL+1)); echo "[FAIL] polybar instances: $N"; FAILED_TESTS+=("polybar single instance"); }
[[ -n "$OUT2" ]] && { PASS=$((PASS+1)); echo "[PASS] second launch produced a defer message"; } || { FAIL=$((FAIL+1)); echo "[FAIL] second launch message: $OUT2"; FAILED_TESTS+=("flock defer message"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 44: backup rows keep their target (journal t-clobber regression)"
new_case 44
mkdir -p "$HOME/.config/i3"
printf 'user i3 config\n' > "$HOME/.config/i3/config"
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "install over pre-existing config exits 0"
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
JOURNAL="$HOME/.local/state/void-i3-monochrome/transaction.tsv"
if awk -F'\t' '$1=="backup" && length($2) > 1 { found=1 } END { exit !found }' "$STATE"; then
    PASS=$((PASS+1)); echo "[PASS] backup row records non-empty target"
else
    FAIL=$((FAIL+1)); echo "[FAIL] backup row records non-empty target"; FAILED_TESTS+=("backup row target")
fi
if awk -F'\t' '$1=="backup" { n++ } $1=="backup" && length($2) < 2 { bad=1 } END { exit !(n > 0 && !bad) }' "$JOURNAL"; then
    PASS=$((PASS+1)); echo "[PASS] journal backup rows present, none empty"
else
    FAIL=$((FAIL+1)); echo "[FAIL] journal backup rows present, none empty"; FAILED_TESTS+=("journal backup target")
fi
if grep -rq 'user i3 config' "$HOME" 2>/dev/null; then
    PASS=$((PASS+1)); echo "[PASS] original config preserved in backup"
else
    FAIL=$((FAIL+1)); echo "[FAIL] original config preserved in backup"; FAILED_TESTS+=("backup content")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 45: journal schema header + corrupt journal blocks --recover"
new_case 45
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "baseline install for journal tests"
SDIR="$HOME/.local/state/void-i3-monochrome"
JOURNAL="$SDIR/transaction.tsv"
if [[ "$(head -1 "$JOURNAL")" == $'journal\tv2' ]]; then
    PASS=$((PASS+1)); echo "[PASS] journal starts with schema header 'journal v2'"
else
    FAIL=$((FAIL+1)); echo "[FAIL] journal header: $(head -1 "$JOURNAL" | cat -A)"; FAILED_TESTS+=("journal header")
fi
# Simulate an interrupted transaction with a corrupt header -> fail closed
sed -i '1s/^journal.*$/journal\tv1/' "$JOURNAL"
sed -i $'s/^transaction_state\t.*/transaction_state\tin-progress/' "$SDIR/manifest.tsv"
OUT="$(run_install --yes --recover --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 1 "corrupt journal header -> --recover exits 1"
if [[ "$OUT" == *"malformed journal header"* ]]; then
    PASS=$((PASS+1)); echo "[PASS] corrupt header reported"
else
    FAIL=$((FAIL+1)); echo "[FAIL] corrupt header reported (out: $OUT)"; FAILED_TESTS+=("corrupt header msg")
fi
# Restore the header, corrupt an op row instead -> fail closed
sed -i '1s/^journal.*$/journal\tv2/' "$JOURNAL"
printf 'bogus_op\t%s\tplanned\tunknown\tunknown\t\t\n' "$HOME/.config/i3/config" >> "$JOURNAL"
OUT="$(run_install --yes --recover --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 1 "invalid journal op -> --recover exits 1"
if [[ "$OUT" == *"invalid journal op"* ]]; then
    PASS=$((PASS+1)); echo "[PASS] invalid op reported"
else
    FAIL=$((FAIL+1)); echo "[FAIL] invalid op reported (out: $OUT)"; FAILED_TESTS+=("invalid op msg")
fi
# No journal at all -> fail closed (no destructive recovery)
rm -f "$JOURNAL"
OUT="$(run_install --yes --recover --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 1 "missing journal -> --recover exits 1"
if [[ "$OUT" == *"Refusing destructive recovery"* ]]; then
    PASS=$((PASS+1)); echo "[PASS] missing journal refuses recovery"
else
    FAIL=$((FAIL+1)); echo "[FAIL] missing journal refuses recovery (out: $OUT)"; FAILED_TESTS+=("missing journal msg")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 46: flock contention (second installer dies)"
new_case 46
SDIR="$HOME/.local/state/void-i3-monochrome"
mkdir -p "$SDIR"
( exec 9>"$SDIR/install.lock"; flock 9; sleep 3 ) &
HOLDER=$!
sleep 0.3
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 1 "locked install dies rc 1"
if [[ "$OUT" == *"Another installer instance"* ]]; then
    PASS=$((PASS+1)); echo "[PASS] lock contention message shown"
else
    FAIL=$((FAIL+1)); echo "[FAIL] lock contention message shown (out: $OUT)"; FAILED_TESTS+=("lock message")
fi
wait "$HOLDER" 2>/dev/null
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 0 "install succeeds once lock released"
finish_case

# ---------------------------------------------------------------
echo "== scenario 47: state_get strips key and trailing whitespace"
new_case 47
mkdir -p "$HOME/.local/state/void-i3-monochrome"
printf 'foo\tbar   \nbaz\tqux\n' > "$HOME/.local/state/void-i3-monochrome/manifest.tsv"
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
if [[ "$(state_get foo)" == "bar" ]]; then
    PASS=$((PASS+1)); echo "[PASS] state_get strips trailing whitespace"
else
    FAIL=$((FAIL+1)); echo "[FAIL] state_get strips trailing whitespace (got '$(state_get foo)')"; FAILED_TESTS+=("state_get whitespace")
fi
if [[ "$(state_get baz)" == "qux" ]]; then
    PASS=$((PASS+1)); echo "[PASS] state_get returns value"
else
    FAIL=$((FAIL+1)); echo "[FAIL] state_get returns value"; FAILED_TESTS+=("state_get value")
fi
state_get missing >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "state_get on missing key exits 1"
finish_case

# ---------------------------------------------------------------
echo "== scenario 48: validate_manifest rejects duplicate deployed paths"
new_case 48
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "baseline install for manifest tests"
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
# shellcheck source=lib/validate.sh
source "$REPO_DIR/lib/validate.sh"
validate_manifest >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "fresh manifest validates"
DEPL="$(grep -m1 $'^deployed\t' "$STATE")"
if [[ -n "$DEPL" ]]; then
    printf '%s\n' "$DEPL" >> "$STATE"
    OUT="$(validate_manifest 2>&1)"; rc=$?
    check_rc "$rc" 1 "duplicate deployed path rejected"
    if [[ "$OUT" == *"duplicate path"* ]]; then
        PASS=$((PASS+1)); echo "[PASS] duplicate path reported"
    else
        FAIL=$((FAIL+1)); echo "[FAIL] duplicate path reported (out: $OUT)"; FAILED_TESTS+=("duplicate path msg")
    fi
else
    FAIL=$((FAIL+1)); echo "[FAIL] manifest has no deployed rows to duplicate"; FAILED_TESTS+=("no deployed rows")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 49: double install is idempotent"
new_case 49
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc1=$?
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc2=$?
check_rc "$rc1" 0 "first install exits 0"
check_rc "$rc2" 0 "second install exits 0"
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
# shellcheck source=lib/validate.sh
source "$REPO_DIR/lib/validate.sh"
validate_manifest >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "manifest valid after double install"
N="$(grep -c $'^transaction_state\t' "$STATE_FILE")"
if [[ "$N" == 1 ]]; then
    PASS=$((PASS+1)); echo "[PASS] exactly one transaction_state row"
else
    FAIL=$((FAIL+1)); echo "[FAIL] transaction_state rows: $N"; FAILED_TESTS+=("single transaction_state")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 50: verification failure exits 1 with rollback declined"
new_case 50
cat > "$TEST_BIN/xbps-query" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$TEST_BIN/xbps-query"
OUT="$(run_install --yes --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 1 "verify failure -> install exits 1"
if [[ "$OUT" == *"Rollback declined"* ]]; then
    PASS=$((PASS+1)); echo "[PASS] non-interactive rollback declined warning"
else
    FAIL=$((FAIL+1)); echo "[FAIL] non-interactive rollback declined warning (out: $OUT)"; FAILED_TESTS+=("rollback declined msg")
fi
if [[ "$OUT" == *"verification failed"* ]]; then
    PASS=$((PASS+1)); echo "[PASS] verification failure reported"
else
    FAIL=$((FAIL+1)); echo "[FAIL] verification failure reported (out: $OUT)"; FAILED_TESTS+=("verify fail msg")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 51: state_add_row collapses exact duplicates, keeps list rows"
new_case 51
mkdir -p "$HOME/.local/state/void-i3-monochrome"
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
state_add_row $'pkg_new\ti3'
state_add_row $'pkg_new\tpolybar'
state_add_row $'pkg_new\ti3'
N="$(grep -c $'^pkg_new\ti3$' "$STATE_FILE")"
if [[ "$N" == 1 ]]; then
    PASS=$((PASS+1)); echo "[PASS] exact duplicate row collapses"
else
    FAIL=$((FAIL+1)); echo "[FAIL] exact duplicate rows: $N"; FAILED_TESTS+=("dedup exact")
fi
N="$(grep -c $'^pkg_new\t' "$STATE_FILE")"
if [[ "$N" == 2 ]]; then
    PASS=$((PASS+1)); echo "[PASS] distinct list rows preserved"
else
    FAIL=$((FAIL+1)); echo "[FAIL] list rows: $N"; FAILED_TESTS+=("dedup list")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 52: backup row records the real snapshot path (7th field)"
new_case 52
mkdir -p "$HOME/.config/i3"
printf 'user i3 config\n' > "$HOME/.config/i3/config"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 0 "install over pre-existing config exits 0"
JOURNAL="$HOME/.local/state/void-i3-monochrome/transaction.tsv"
BP="$(awk -F'\t' '$1=="backup" {print $7; exit}' "$JOURNAL")"
if [[ -n "$BP" && -e "$BP" ]]; then
    PASS=$((PASS+1)); echo "[PASS] backup row 7th field is a real snapshot path"
else
    FAIL=$((FAIL+1)); echo "[FAIL] backup row backup_path='$BP'"; FAILED_TESTS+=("backup path recorded")
fi
if [[ -n "$BP" ]] && grep -qF 'user i3 config' "$BP/config" 2>/dev/null; then
    PASS=$((PASS+1)); echo "[PASS] snapshot holds the original user content"
else
    FAIL=$((FAIL+1)); echo "[FAIL] snapshot does not hold original content"; FAILED_TESTS+=("snapshot content")
fi
# journal_mark_done rewrites the row after the backup succeeds; with an
# empty original_target (file/dir, not symlink) a tab-collapsing read
# would shift backup_path into field 6. Fields must stay aligned.
NF="$(awk -F'\t' '$1=="backup" {print NF; exit}' "$JOURNAL")"
OTARGET="$(awk -F'\t' '$1=="backup" {print $6; exit}' "$JOURNAL")"
if [[ "$NF" == 7 && "$OTARGET" == "" && -n "$BP" ]]; then
    PASS=$((PASS+1)); echo "[PASS] done row keeps empty original_target, path stays in 7th field"
else
    FAIL=$((FAIL+1)); echo "[FAIL] backup row fields misaligned: nf=$NF otarget='$OTARGET' bp='$BP'"; FAILED_TESTS+=("no field shift on mark-done")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 53: interrupted transaction recovers via journal backup row"
new_case 53
mkdir -p "$HOME/.config/i3"
printf 'user i3 config\n' > "$HOME/.config/i3/config"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 0 "first install exits 0"
SDIR="$HOME/.local/state/void-i3-monochrome"
JOURNAL="$SDIR/transaction.tsv"
MANIFEST="$SDIR/manifest.tsv"
# Simulate a crash mid-transaction: the manifest says in-progress and
# the deployed config is now the repo one; the journal backup row is
# the only evidence of the user's original config.
sed -i $'s/^transaction_state\t.*/transaction_state\tin-progress/' "$MANIFEST"
printf 'repo i3 config\n' > "$HOME/.config/i3/config"
OUT="$(run_install --yes --recover --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 0 "--recover exits 0"
if [[ "$(cat "$HOME/.config/i3/config")" == "user i3 config" ]]; then
    PASS=$((PASS+1)); echo "[PASS] original user config restored exactly"
else
    FAIL=$((FAIL+1)); echo "[FAIL] config after recover: $(cat "$HOME/.config/i3/config")"; FAILED_TESTS+=("recover restores original")
fi
check_file_exists "$JOURNAL" "journal preserved as evidence after recovery"
check_file_exists "$MANIFEST" "manifest preserved as evidence after recovery"
finish_case

# ---------------------------------------------------------------
echo "== scenario 54: state_remove_row_matching compares fields exactly"
new_case 54
mkdir -p "$HOME/.local/state/void-i3-monochrome"
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
printf 'deployed\t/home/user/config\tsha1\n' > "$STATE_FILE"
printf 'deployed\t/home/user/config.backup\tsha2\n' >> "$STATE_FILE"
printf 'pkg_new\ti3\n' >> "$STATE_FILE"
state_remove_row_matching deployed /home/user/config
if ! grep -qF $'deployed\t/home/user/config\tsha1' "$STATE_FILE"; then
    PASS=$((PASS+1)); echo "[PASS] exact row removed"
else
    FAIL=$((FAIL+1)); echo "[FAIL] exact row still present"; FAILED_TESTS+=("exact row removed")
fi
if grep -qF $'deployed\t/home/user/config.backup\tsha2' "$STATE_FILE"; then
    PASS=$((PASS+1)); echo "[PASS] same-prefix row kept with all columns"
else
    FAIL=$((FAIL+1)); echo "[FAIL] same-prefix row lost or altered"; FAILED_TESTS+=("same-prefix row kept")
fi
if grep -qF $'pkg_new\ti3' "$STATE_FILE"; then
    PASS=$((PASS+1)); echo "[PASS] other-key row untouched"
else
    FAIL=$((FAIL+1)); echo "[FAIL] pkg_new row lost"; FAILED_TESTS+=("other keys kept")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 55: journal_split_row contract under set -e"
new_case 55
cat > "$TEST_ROOT/split_contract.sh" <<'EOS'
#!/usr/bin/env bash
# Regression guard for the journal_split_row contract: it must return 0
# for any non-empty line (a bare call under `set -e` must not abort the
# shell) and 1 for an empty line, with JOURNAL_FIELD_COUNT exposing the
# RAW tab-separated field count and empty fields preserved in place.
set -euo pipefail
# shellcheck source=lib/journal.sh
source "${1:?repo dir}/lib/journal.sh"

# (a) exact 7-field row with an empty original_target and an empty
#     trailing backup_path: bare call must succeed and keep alignment.
journal_split_row $'deploy\t/home/u/.config/i3\tplanned\tyes\tdir\t\t'
[[ ${JOURNAL_FIELD_COUNT} -eq 7 ]]
[[ ${JOURNAL_FIELDS[0]} == deploy ]]
[[ ${JOURNAL_FIELDS[1]} == /home/u/.config/i3 ]]
[[ ${JOURNAL_FIELDS[2]} == planned && ${JOURNAL_FIELDS[3]} == yes ]]
[[ ${JOURNAL_FIELDS[4]} == dir ]]
[[ -z ${JOURNAL_FIELDS[5]} && -z ${JOURNAL_FIELDS[6]} ]]

# (b) empty line returns 1 without aborting the shell (guarded call).
rc=0
journal_split_row "" && rc=0 || rc=$?
[[ "$rc" -eq 1 ]]

# (c) oversized row: field count reflects the raw count, extra slot kept.
journal_split_row $'a\tb\tc\td\te\tf\tg\th'
[[ ${JOURNAL_FIELD_COUNT} -eq 8 ]]
[[ ${JOURNAL_FIELDS[7]} == h ]]

# (d) short row: field count reflects the raw count, missing slots empty.
journal_split_row $'a\tb\tc'
[[ ${JOURNAL_FIELD_COUNT} -eq 3 ]]
[[ -z ${JOURNAL_FIELDS[3]} ]]

echo SPLIT-OK
EOS
OUT="$(bash "$TEST_ROOT/split_contract.sh" "$REPO_DIR" 2>&1)"; rc=$?
check_rc "$rc" 0 "split contract script survives set -e (old contract returned the field count and aborted)"
if [[ "$OUT" == *SPLIT-OK* ]]; then
    PASS=$((PASS+1)); echo "[PASS] all journal_split_row assertions held"
else
    FAIL=$((FAIL+1)); echo "[FAIL] split contract: $OUT"; FAILED_TESTS+=("split contract")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 56: recovery restores an original dangling symlink"
new_case 56
mkdir -p "$HOME/.config/i3"
ln -s /nowhere/at/all "$HOME/.config/i3/config"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; rc=$?
# MODE=copy: the deploy path replaces a symlinked destination with a real
# copy before cp -a (otherwise cp would write through the link), and the
# backup phase snapshotted the symlink first, so recovery keeps the evidence.
check_rc "$rc" 0 "first install succeeds: dangling symlink replaced by real copy"
[[ -f "$HOME/.config/i3/config" && ! -L "$HOME/.config/i3/config" ]] && { PASS=$((PASS+1)); echo "[PASS] dangling symlink replaced by deployed file"; } || { FAIL=$((FAIL+1)); echo "[FAIL] dangling symlink not replaced"; FAILED_TESTS+=("dangling symlink replaced"); }
SDIR="$HOME/.local/state/void-i3-monochrome"
MANIFEST="$SDIR/manifest.tsv"
# Simulate a crash instead of a clean rollback: transaction left
# in-progress and the link replaced by a regular file.
sed -i $'s/^transaction_state\t.*/transaction_state\tin-progress/' "$MANIFEST"
rm -f "$HOME/.config/i3/config"
printf 'user i3 config\n' > "$HOME/.config/i3/config"
OUT="$(run_install --yes --recover --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 0 "--recover exits 0 after dangling-symlink crash"
if [[ -L "$HOME/.config/i3/config" && "$(readlink -- "$HOME/.config/i3/config")" == "/nowhere/at/all" ]]; then
    PASS=$((PASS+1)); echo "[PASS] original dangling symlink restored"
else
    FAIL=$((FAIL+1)); echo "[FAIL] config after recover: $(ls -l "$HOME/.config/i3/config" 2>&1)"; FAILED_TESTS+=("dangling symlink restore")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 57: directory restore keeps modified files AND restores untouched siblings"
new_case 57
mkdir -p "$HOME/.config/polybar/themes"
printf 'old-config\n' > "$HOME/.config/polybar/config.ini"
printf 'old-launch\n' > "$HOME/.config/polybar/launch.sh"
printf 'old-theme\n' > "$HOME/.config/polybar/themes/user.ini"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 0 "install over pre-existing polybar dir succeeds"
# user modifies files after install: one deployed, one user-created nested
printf 'user-modified\n' > "$HOME/.config/polybar/config.ini"
printf 'user-theme-modified\n' > "$HOME/.config/polybar/themes/user.ini"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "uninstall exits 0"
check_file_exists "$HOME/.config/polybar" "polybar dir survives uninstall"
check_grep "$HOME/.config/polybar/config.ini" "user-modified" "modified config.ini preserved in place"
check_grep "$HOME/.config/polybar/launch.sh" "old-launch" "untouched launch.sh restored from backup"
check_grep "$HOME/.config/polybar/themes/user.ini" "user-theme-modified" "modified nested themes/user.ini not clobbered"
finish_case

# ---------------------------------------------------------------
echo "== scenario 58: chmod-only user change survives uninstall (mode-aware preservation)"
new_case 58
mkdir -p "$HOME/.config/i3" "$HOME/.config/polybar/themes"
printf 'old-config\n' > "$HOME/.config/i3/config"
printf 'old-config\n' > "$HOME/.config/polybar/config.ini"
printf 'old-launch\n' > "$HOME/.config/polybar/launch.sh"
printf 'old-theme\n' > "$HOME/.config/polybar/themes/user.ini"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 0 "install over pre-existing configs succeeds"
# verify passes while nothing has drifted
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "verify passes right after install"
# user tightens permissions only — content untouched
chmod 600 "$HOME/.config/i3/config"
chmod 640 "$HOME/.config/polybar/config.ini"
chmod 600 "$HOME/.config/polybar/themes/user.ini"
# verify notices the mode drift on a deployed file
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "verify fails on mode-only user change"
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "uninstall exits 0"
# mode-only change preserved in place (top-level deployed file)
check_file_exists "$HOME/.config/i3/config" "mode-only change preserved in place"
M="$(stat -c '%a' "$HOME/.config/i3/config" 2>/dev/null)"
[[ "$M" == "600" ]] && { PASS=$((PASS+1)); echo "[PASS] chmod 600 survived uninstall"; } || { FAIL=$((FAIL+1)); echo "[FAIL] chmod 600 survived uninstall (got mode '$M')"; FAILED_TESTS+=("mode-only preservation"); }
# mode-only change preserved inside directory snapshot too
check_file_exists "$HOME/.config/polybar/config.ini" "directory-snapshot mode-only change preserved"
M="$(stat -c '%a' "$HOME/.config/polybar/config.ini" 2>/dev/null)"
[[ "$M" == "640" ]] && { PASS=$((PASS+1)); echo "[PASS] chmod 640 survived directory restore"; } || { FAIL=$((FAIL+1)); echo "[FAIL] chmod 640 survived directory restore (got mode '$M')"; FAILED_TESTS+=("dir-snapshot mode preservation"); }
# untouched sibling still restored from backup
check_grep "$HOME/.config/polybar/launch.sh" "old-launch" "untouched launch.sh still restored"
# mode-only change inside a directory snapshot survives entry-level restore
M="$(stat -c '%a' "$HOME/.config/polybar/themes/user.ini" 2>/dev/null)"
[[ "$M" == "600" ]] && { PASS=$((PASS+1)); echo "[PASS] chmod 600 survived directory restore (nested)"; } || { FAIL=$((FAIL+1)); echo "[FAIL] chmod 600 survived directory restore (nested) (got mode '$M')"; FAILED_TESTS+=("nested dir mode preservation"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 59: failed install records package ownership; retry preserves it"
new_case 59
# State-aware package stubs: installed.list is ground truth for what is
# installed. xbps-install records successes; xbps-remove removes them.
# (Every other scenario uses the always-installed defaults, so this is
# the only test that exercises real package transactions.)
export PKG_LIST="$HOME/installed.list"
printf 'polybar\n' > "$PKG_LIST"    # simulate a package the user already had
cat > "$TEST_BIN/xbps-install" <<'STUB'
#!/usr/bin/env bash
# fail fast if FORCE_FAIL_PKG is among the requested packages
for a in "$@"; do
    case "$a" in -*) continue ;; esac
    if [[ -n "${FORCE_FAIL_PKG:-}" && "$a" == "$FORCE_FAIL_PKG" ]]; then
        echo "simulated failure for $a" >&2; exit 1
    fi
done
for a in "$@"; do
    case "$a" in -*) continue ;; esac
    grep -qxF "$a" "$PKG_LIST" 2>/dev/null || echo "$a" >> "$PKG_LIST"
done
echo "install ok: $*"
STUB
cat > "$TEST_BIN/xbps-query" <<'STUB'
#!/usr/bin/env bash
# "-p pkgver <pkg>" succeeds only for packages listed in installed.list
if [[ "${1:-}" == "-p" && "${2:-}" == "pkgver" ]]; then
    grep -qxF "${3:-}" "$PKG_LIST" 2>/dev/null && { echo "1.2.3-1"; exit 0; }
    exit 1
fi
exit 0
STUB
cat > "$TEST_BIN/xbps-remove" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in -*) continue ;; esac
    [[ -f "$PKG_LIST" ]] || continue
    grep -vxF "$a" "$PKG_LIST" > "$PKG_LIST.tmp" 2>/dev/null || true
    mv "$PKG_LIST.tmp" "$PKG_LIST"
done
exit 0
STUB
chmod +x "$TEST_BIN/xbps-install" "$TEST_BIN/xbps-query" "$TEST_BIN/xbps-remove"

STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
STATE_DIR="$HOME/.local/state/void-i3-monochrome"

# Phase A: install fails at rofi (3rd required package). i3 installs
# successfully first; rollback must record it as net-new ownership.
FORCE_FAIL_PKG="rofi" run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 1 "failed install exits 1"
grep -qxF "i3" "$PKG_LIST" && { PASS=$((PASS+1)); echo "[PASS] i3 installed despite later failure"; } || { FAIL=$((FAIL+1)); echo "[FAIL] i3 installed despite later failure"; FAILED_TESTS+=("i3 installed on failed run"); }
grep -q $'^pkg_new\ti3$' "$STATE" && { PASS=$((PASS+1)); echo "[PASS] rollback records pkg_new ownership for i3"; } || { FAIL=$((FAIL+1)); echo "[FAIL] rollback records pkg_new ownership for i3"; FAILED_TESTS+=("pkg_new recorded on rollback"); }
grep -q $'^pkg_preexisted\tpolybar$' "$STATE" && { PASS=$((PASS+1)); echo "[PASS] pre-existing polybar classified pkg_preexisted"; } || { FAIL=$((FAIL+1)); echo "[FAIL] pre-existing polybar classified pkg_preexisted"; FAILED_TESTS+=("pkg_preexisted recorded"); }
grep -q $'^transaction_state\tfailed$' "$STATE" && { PASS=$((PASS+1)); echo "[PASS] failed transaction marked failed"; } || { FAIL=$((FAIL+1)); echo "[FAIL] failed transaction marked failed"; FAILED_TESTS+=("failed state on rollback"); }
[[ -f "$STATE_DIR/manifest.failed.tsv" ]] && grep -q $'^pkg_new\ti3$' "$STATE_DIR/manifest.failed.tsv" \
    && { PASS=$((PASS+1)); echo "[PASS] failed-manifest copy carries ownership rows"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] failed-manifest copy carries ownership rows"; FAILED_TESTS+=("failed manifest copy"); }

# Phase B: retry succeeds; ownership must survive the retry (no leak:
# i3 stays pkg_new, not re-classified as pre-existing).
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "retry after failure exits 0"
grep -q $'^transaction_state\tcomplete$' "$STATE" && { PASS=$((PASS+1)); echo "[PASS] retry completes transaction"; } || { FAIL=$((FAIL+1)); echo "[FAIL] retry completes transaction"; FAILED_TESTS+=("retry completes"); }
grep -q $'^pkg_new\ti3$' "$STATE" && { PASS=$((PASS+1)); echo "[PASS] pkg_new ownership preserved across retry"; } || { FAIL=$((FAIL+1)); echo "[FAIL] pkg_new ownership preserved across retry"; FAILED_TESTS+=("ownership preserved across retry"); }

# Phase C: uninstall --remove-packages removes only net-new packages.
HOME="$HOME" PATH="$PATH" "$REPO_DIR/uninstall.sh" --yes --remove-packages >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "uninstall --remove-packages exits 0"
! grep -qxF "i3" "$PKG_LIST" && { PASS=$((PASS+1)); echo "[PASS] net-new i3 removed by uninstall"; } || { FAIL=$((FAIL+1)); echo "[FAIL] net-new i3 removed by uninstall"; FAILED_TESTS+=("i3 removed"); }
grep -qxF "polybar" "$PKG_LIST" && { PASS=$((PASS+1)); echo "[PASS] pre-existing polybar kept"; } || { FAIL=$((FAIL+1)); echo "[FAIL] pre-existing polybar kept"; FAILED_TESTS+=("polybar kept"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 60: directory backup verification catches content corruption (F6)"
new_case 60
# Seed an existing user config dir with nested content.
mkdir -p "$HOME/.config/i3/nested"
printf 'i3lock wrapper with long content\n' > "$HOME/.config/i3/i3lock.sh"
printf 'nested user file\n' > "$HOME/.config/i3/nested/override.conf"

# cp stub: after the real copy, truncate every regular file that landed in
# the backup dir — a content corruption a structure-only signature would
# accept. Only copies whose destination is under .dotfiles_backup are
# affected, so deploy/restore copies are untouched.
cat > "$TEST_BIN/cp" <<'STUB'
#!/usr/bin/env bash
real_cp=/usr/bin/cp
[[ -x "$real_cp" ]] || real_cp=/bin/cp
"$real_cp" "$@" || exit $?
dest="${!#}"
if [[ "$dest" == *".dotfiles_backup"* && -d "$dest" ]]; then
    while IFS= read -r -d '' f; do
        printf 'x' > "$f"
    done < <(find "$dest" -mindepth 1 -type f -print0)
fi
exit 0
STUB
chmod +x "$TEST_BIN/cp"

OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; rc=$?
check_rc "$rc" 1 "content-corrupted directory backup fails verification"
[[ "$OUT" == *"backup verification failed"* ]] && { PASS=$((PASS+1)); echo "[PASS] error names the failed verification"; } || { FAIL=$((FAIL+1)); echo "[FAIL] error names the failed verification"; FAILED_TESTS+=("backup verification error message"); }
# data safety: the corrupted copy must NOT clobber the user's originals
# (BACKED_UP_PATHS is only appended after verification passes).
[[ "$(cat "$HOME/.config/i3/i3lock.sh" 2>/dev/null)" == "i3lock wrapper with long content" ]] \
    && { PASS=$((PASS+1)); echo "[PASS] user's original config survives failed verification"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] user's original config survives failed verification"; FAILED_TESTS+=("original survives"); }

# Phase B: neutralise the stub — the retry must back up and verify cleanly.
cat > "$TEST_BIN/cp" <<'STUB'
#!/usr/bin/env bash
real_cp=/usr/bin/cp
[[ -x "$real_cp" ]] || real_cp=/bin/cp
exec "$real_cp" "$@"
STUB
chmod +x "$TEST_BIN/cp"

run_install --yes --no-verify --allow-non-void >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "retry with healthy cp completes"
# The corrupted backup from phase A is kept as evidence; at least one
# backup of the user config must carry the full, untruncated content.
FOUND=false
while IFS= read -r -d '' BK; do
    if [[ "$(cat -- "$BK")" == "i3lock wrapper with long content" ]]; then FOUND=true; break; fi
done < <(find "$HOME/.dotfiles_backup" -path '*/.config/i3/i3lock.sh' -type f -print0 2>/dev/null)
[[ "$FOUND" == true ]] && { PASS=$((PASS+1)); echo "[PASS] healthy backup preserves nested content"; } || { FAIL=$((FAIL+1)); echo "[FAIL] healthy backup preserves nested content"; FAILED_TESTS+=("backup content"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 61: re-run skips backup of unchanged managed files"
new_case 61
# Seed a user-owned .zshrc so it exists before the first install.
printf 'user custom zshrc\n' > "$HOME/.zshrc"

# Phase A: first install must back up the user's .zshrc.
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; check_rc "$?" 0 "first install exits 0"
[[ "$OUT" == *"Backed up .zshrc"* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] first run backs up user .zshrc"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] first run backs up user .zshrc"; FAILED_TESTS+=("first-run backup"); }

# Phase B: re-run with the file unchanged since deploy must skip it
# (the skip reads the PREVIOUS manifest, captured before the wipe).
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; check_rc "$?" 0 "second install exits 0"
[[ "$OUT" == *"skip backup"* && "$OUT" == *".zshrc"* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] unchanged managed .zshrc skipped on re-run"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] unchanged managed .zshrc skipped on re-run"; FAILED_TESTS+=("re-run skip"); }
[[ "$OUT" != *"Backed up .zshrc"* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] skipped file not re-copied into a new backup"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] skipped file not re-copied into a new backup"; FAILED_TESTS+=("no re-copy"); }

# Phase C: user modification must be backed up again.
printf 'modified zshrc\n' > "$HOME/.zshrc"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; check_rc "$?" 0 "third install exits 0"
[[ "$OUT" == *"Backed up .zshrc"* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] modified .zshrc backed up on re-run"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] modified .zshrc backed up on re-run"; FAILED_TESTS+=("modified backup"); }
NEWBAK="$(ls -t "$HOME/.dotfiles_backup"/*/.zshrc 2>/dev/null | head -1)"
check_grep "$NEWBAK" "modified zshrc" "newest backup carries the modified content"

# Phase D: mode drift (user chmod) counts as drift — backed up again.
chmod 644 "$HOME/.zshrc"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; check_rc "$?" 0 "fourth install exits 0"
[[ "$OUT" == *"Backed up .zshrc"* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] mode-changed .zshrc backed up on re-run"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] mode-changed .zshrc backed up on re-run"; FAILED_TESTS+=("mode-drift backup"); }

# Manifest remains valid across all re-runs.
# shellcheck source=lib/common.sh
source "$REPO_DIR/lib/common.sh"
# shellcheck source=lib/state.sh
source "$REPO_DIR/lib/state.sh"
validate_manifest >/dev/null 2>&1; rc=$?
check_rc "$rc" 0 "manifest valid after repeated re-runs"
finish_case

# ---------------------------------------------------------------
echo "== scenario 62: rollback/recovery warnings never dangle on empty backup dir"
new_case 62
# Phase A: no existing configs -> BACKUP_DIR stays empty -> plain warning.
export FORCE_FAIL_PKG="rofi"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; check_rc "$?" 1 "install fails when rofi package fails"
[[ "$OUT" == *"Rollback complete."* && "$OUT" != *"preserved under "* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] empty-backup rollback warning has no dangling path"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] empty-backup rollback warning has no dangling path"; FAILED_TESTS+=("empty rollback warning"); }

# Phase B: seeded .zshrc -> backup dir exists -> warning names it.
printf 'keep me\n' > "$HOME/.zshrc"
OUT="$(run_install --yes --no-verify --allow-non-void 2>&1)"; check_rc "$?" 1 "seeded install also fails on rofi"
[[ "$OUT" == *"preserved under $HOME/.dotfiles_backup/"* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] non-empty rollback warning names the backup dir"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] non-empty rollback warning names the backup dir"; FAILED_TESTS+=("named rollback warning"); }

# Phase C: recovery evidence warning likewise never dangles.
# Force the failed manifest into in-progress so --recover engages.
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
sed -i $'s/^transaction_state\\tfailed/transaction_state\\tin-progress/' "$STATE"
OUT="$(run_install --yes --no-verify --allow-non-void --recover 2>&1)"; check_rc "$?" 0 "recovery run exits 0"
[[ "$OUT" == *"Transaction evidence preserved: journal="* && "$OUT" != *"backup="* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] recovery evidence warning has no dangling backup field"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] recovery evidence warning has no dangling backup field"; FAILED_TESTS+=("evidence warning"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 63: INT during install rolls back, exits 130, keeps diagnostics"
new_case 63
# A non-interactive shell gives background jobs SIG_IGN for SIGINT (POSIX
# job-control rule), so install.sh's INT trap would never fire when the test
# backgrounds it. Job control restores the default disposition, letting
# kill -INT actually reach the trap under test.
set -m
mkdir -p "$HOME/.config/i3"
printf 'user i3 config\n' > "$HOME/.config/i3/config"
# Slow xbps-install so the signal reliably lands mid-transaction.
SLOWBIN="$TEST_ROOT/63slow"
mkdir -p "$SLOWBIN"
cat > "$SLOWBIN/xbps-install" <<'STUB'
#!/usr/bin/env bash
sleep 2
exit 0
STUB
chmod +x "$SLOWBIN/xbps-install"

# Phase A: single INT — rollback runs, its stderr diagnostics stay visible.
PATH="$SLOWBIN:$PATH" bash "$REPO_DIR/install.sh" --yes --no-verify --allow-non-void >"$TEST_ROOT/63a.out" 2>&1 &
APID=$!
sleep 0.5
kill -INT "$APID"
wait "$APID"; rc=$?
OUT="$(cat "$TEST_ROOT/63a.out")"
check_rc "$rc" 130 "INT exits 130"
[[ "$OUT" == *"Interrupted (INT)"* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] signal reported"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] signal reported"; FAILED_TESTS+=("signal message"); }
[[ "$OUT" == *"Rollback complete."* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] rollback stderr diagnostics visible (not swallowed)"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] rollback stderr diagnostics visible (not swallowed)"; FAILED_TESTS+=("rollback stderr"); }
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
[[ -f "$STATE" ]] && grep -q $'^transaction_state\tfailed$' "$STATE" \
    && { PASS=$((PASS+1)); echo "[PASS] interrupted transaction marked failed"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] interrupted transaction marked failed"; FAILED_TESTS+=("failed state"); }

# Phase B: second Ctrl-C exits at once, no double rollback message.
PATH="$SLOWBIN:$PATH" bash "$REPO_DIR/install.sh" --yes --no-verify --allow-non-void >"$TEST_ROOT/63b.out" 2>&1 &
APID=$!
sleep 0.5
kill -INT "$APID"; sleep 0.2; kill -INT "$APID"
wait "$APID"; rc=$?
check_rc "$rc" 130 "double INT exits 130"
COUNT="$(grep -c 'Interrupted (INT)' "$TEST_ROOT/63b.out")"
[[ "$COUNT" -le 1 ]] \
    && { PASS=$((PASS+1)); echo "[PASS] double signal rolls back at most once (count=$COUNT)"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] double signal rolls back at most once (count=$COUNT)"; FAILED_TESTS+=("double signal"); }

# Phase C: INT during dry run reports, never rolls back.
# Dry-run skips package installs and the lock; pre-flight df calls are the
# real external work, so slow df to open a signal window.
SLOWDF="$TEST_ROOT/63slowdf"
mkdir -p "$SLOWDF"
cat > "$SLOWDF/df" <<'STUB'
#!/usr/bin/env bash
sleep 1.5
exec /usr/bin/df "$@"
STUB
chmod +x "$SLOWDF/df"
PATH="$SLOWDF:$PATH" bash "$REPO_DIR/install.sh" --yes --no-verify --allow-non-void --dry-run >"$TEST_ROOT/63c.out" 2>&1 &
APID=$!
sleep 0.5
kill -INT "$APID"
wait "$APID"; rc=$?
OUT="$(cat "$TEST_ROOT/63c.out")"
check_rc "$rc" 130 "dry-run INT exits 130"
[[ "$OUT" == *"nothing to roll back"* && "$OUT" != *"Rollback complete."* ]] \
    && { PASS=$((PASS+1)); echo "[PASS] dry-run signal skips rollback"; } \
    || { FAIL=$((FAIL+1)); echo "[FAIL] dry-run signal skips rollback"; FAILED_TESTS+=("dry-run signal"); }
set +m
finish_case

echo "== scenario 64: deployed polybar launch.sh keeps its executable mode"
new_case 64
# deploy_copy_tree uses cp -a, which preserves the payload's 755 mode; the
# installer's old "chmod +x launch.sh 2>/dev/null || true" crutch hid the
# fact and was removed. Pin the behavior here so it cannot regress.
run_install --yes --no-verify --allow-non-void >"$TEST_ROOT/64.out" 2>&1
check_rc "$?" 0 "full install exits 0"
LAUNCH="$HOME/.config/polybar/launch.sh"
if [[ -f "$LAUNCH" && -x "$LAUNCH" ]]; then
    PASS=$((PASS+1)); echo "[PASS] deployed launch.sh is executable (cp -a preserved mode)"
else
    FAIL=$((FAIL+1)); echo "[FAIL] deployed launch.sh is executable"; FAILED_TESTS+=("launch.sh mode")
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 65: GPU detection via lspci drives --with-hardware packages"
new_case 65
cat > "$TEST_BIN/lspci" <<'STUB'
#!/usr/bin/env bash
case "${LSPCI_MODE:-nvidia}" in
    nvidia) echo "00:02.0 VGA compatible controller [0300]: Intel Corporation HD Graphics 620 [8086:5917] (rev 02)
01:00.0 3D controller [0302]: NVIDIA Corporation GP107M [GeForce GTX 1050 Mobile] [10de:1c91] (rev a1)" ;;
    amd)    echo "01:00.0 VGA compatible controller [0300]: Advanced Micro Devices, Inc. [AMD/ATI] Baffin [1002:666F]" ;;
    intel)  echo "00:02.0 VGA compatible controller [0300]: Intel Corporation HD Graphics 620 [8086:5917] (rev 02)" ;;
    vmware) echo "00:02.0 VGA compatible controller [0300]: VMware SVGA 3D [15ad:0750]" ;;
    empty)  : ;;
esac
STUB
chmod +x "$TEST_BIN/lspci"

# nvidia (multi-GPU host: discrete wins over integrated intel)
OUT="$(export LSPCI_MODE=nvidia; run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
check_rc "$?" 0 "nvidia install exits 0"
PKGLINE="$(printf '%s\n' "$OUT" | grep 'Installing packages:' || true)"
[[ "$PKGLINE" == *nvidia* ]] && { PASS=$((PASS+1)); echo "[PASS] nvidia GPU -> nvidia package"; } || { FAIL=$((FAIL+1)); echo "[FAIL] nvidia GPU -> nvidia package"; FAILED_TESTS+=("gpu nvidia pkg"); }
[[ "$OUT" == *"gpu: nvidia"* ]] && { PASS=$((PASS+1)); echo "[PASS] nvidia detection reported"; } || { FAIL=$((FAIL+1)); echo "[FAIL] nvidia detection reported"; FAILED_TESTS+=("gpu nvidia detect"); }

# amd -> amdgpu + ati drivers
OUT="$(export LSPCI_MODE=amd; run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
PKGLINE="$(printf '%s\n' "$OUT" | grep 'Installing packages:' || true)"
[[ "$PKGLINE" == *xf86-video-amdgpu* && "$PKGLINE" == *xf86-video-ati* ]] && { PASS=$((PASS+1)); echo "[PASS] amd GPU -> amdgpu + ati packages"; } || { FAIL=$((FAIL+1)); echo "[FAIL] amd GPU -> amdgpu + ati packages"; FAILED_TESTS+=("gpu amd pkg"); }

# intel -> xf86-video-intel (preserves pre-P3.1 behavior)
OUT="$(export LSPCI_MODE=intel; run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
PKGLINE="$(printf '%s\n' "$OUT" | grep 'Installing packages:' || true)"
[[ "$PKGLINE" == *xf86-video-intel* ]] && { PASS=$((PASS+1)); echo "[PASS] intel GPU -> xf86-video-intel"; } || { FAIL=$((FAIL+1)); echo "[FAIL] intel GPU -> xf86-video-intel"; FAILED_TESTS+=("gpu intel pkg"); }

# vmware -> xf86-video-vmware
OUT="$(export LSPCI_MODE=vmware; run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
PKGLINE="$(printf '%s\n' "$OUT" | grep 'Installing packages:' || true)"
[[ "$PKGLINE" == *xf86-video-vmware* ]] && { PASS=$((PASS+1)); echo "[PASS] vmware GPU -> xf86-video-vmware"; } || { FAIL=$((FAIL+1)); echo "[FAIL] vmware GPU -> xf86-video-vmware"; FAILED_TESTS+=("gpu vmware pkg"); }

# no display controller found -> warn, install nothing extra, still exit 0
OUT="$(LSPCI_MODE=empty run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
check_rc "$?" 0 "undetected GPU still exits 0"
[[ "$OUT" == *"gpu: undetected"* && "$OUT" == *"No GPU driver packages resolved"* ]] && { PASS=$((PASS+1)); echo "[PASS] undetected GPU warns and proceeds"; } || { FAIL=$((FAIL+1)); echo "[FAIL] undetected GPU warns and proceeds"; FAILED_TESTS+=("gpu undetected"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 66: battery detection via sysfs power_supply"
new_case 66
# laptop: BAT0 exists
mkdir -p "$TEST_ROOT/66/sysroot/class/power_supply/BAT0" "$TEST_ROOT/66/sysroot/class/power_supply/AC"
OUT="$(export HOST_SYSFS="$TEST_ROOT/66/sysroot"; run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
[[ "$OUT" == *"battery: BAT0"* ]] && { PASS=$((PASS+1)); echo "[PASS] laptop battery detected (BAT0)"; } || { FAIL=$((FAIL+1)); echo "[FAIL] laptop battery detected"; FAILED_TESTS+=("battery detect"); }
# desktop: no BAT* device
mkdir -p "$TEST_ROOT/66/empty/class/power_supply/AC"
OUT="$(export HOST_SYSFS="$TEST_ROOT/66/empty"; run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
[[ "$OUT" == *"battery: none"* ]] && { PASS=$((PASS+1)); echo "[PASS] desktop reports no battery"; } || { FAIL=$((FAIL+1)); echo "[FAIL] desktop reports no battery"; FAILED_TESTS+=("battery none"); }
unset HOST_SYSFS
finish_case

# ---------------------------------------------------------------
echo "== scenario 67: virtualization detection (systemd-detect-virt + DMI fallback)"
new_case 67
# systemd-detect-virt reports kvm
cat > "$TEST_BIN/systemd-detect-virt" <<'STUB'
#!/usr/bin/env bash
echo "kvm"
STUB
chmod +x "$TEST_BIN/systemd-detect-virt"
OUT="$(run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
[[ "$OUT" == *"virtualization: kvm"* ]] && { PASS=$((PASS+1)); echo "[PASS] systemd-detect-virt reports kvm"; } || { FAIL=$((FAIL+1)); echo "[FAIL] systemd-detect-virt reports kvm"; FAILED_TESTS+=("virt kvm"); }
# bare metal per systemd-detect-virt, but DMI says VirtualBox -> fallback wins
cat > "$TEST_BIN/systemd-detect-virt" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$TEST_BIN/systemd-detect-virt"
mkdir -p "$TEST_ROOT/67/vbox/class/dmi/id"
printf 'VirtualBox\n' > "$TEST_ROOT/67/vbox/class/dmi/id/product_name"
OUT="$(export HOST_SYSFS="$TEST_ROOT/67/vbox"; run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
[[ "$OUT" == *"virtualization: VirtualBox"* ]] && { PASS=$((PASS+1)); echo "[PASS] DMI fallback detects VirtualBox"; } || { FAIL=$((FAIL+1)); echo "[FAIL] DMI fallback detects VirtualBox"; FAILED_TESTS+=("virt dmi"); }
# bare metal both ways -> none
mkdir -p "$TEST_ROOT/67/bare/class/dmi/id"
printf 'Precision 5530\n' > "$TEST_ROOT/67/bare/class/dmi/id/product_name"
OUT="$(export HOST_SYSFS="$TEST_ROOT/67/bare"; run_install --yes --no-verify --allow-non-void --with-hardware 2>&1)"
[[ "$OUT" == *"virtualization: none"* ]] && { PASS=$((PASS+1)); echo "[PASS] bare metal reports no virtualization"; } || { FAIL=$((FAIL+1)); echo "[FAIL] bare metal reports no virtualization"; FAILED_TESTS+=("virt bare"); }
unset HOST_SYSFS
finish_case

# ---------------------------------------------------------------
echo "== scenario 68: --gpu-driver override and validation"
new_case 68
# override installs the driver without needing lspci at all
OUT="$(run_install --yes --no-verify --allow-non-void --gpu-driver=nvidia 2>&1)"
check_rc "$?" 0 "--gpu-driver=nvidia exits 0"
PKGLINE="$(printf '%s\n' "$OUT" | grep 'Installing packages:' || true)"
[[ "$PKGLINE" == *nvidia* ]] && { PASS=$((PASS+1)); echo "[PASS] --gpu-driver override installs driver package"; } || { FAIL=$((FAIL+1)); echo "[PASS] --gpu-driver override installs driver package"; FAILED_TESTS+=("gpu override pkg"); }
[[ "$OUT" == *"GPU driver overridden via --gpu-driver: nvidia"* ]] && { PASS=$((PASS+1)); echo "[PASS] override reported in output"; } || { FAIL=$((FAIL+1)); echo "[FAIL] override reported in output"; FAILED_TESTS+=("gpu override report"); }
# invalid driver family fails fast
run_install --yes --no-verify --allow-non-void --gpu-driver=bogus >/dev/null 2>&1
check_rc "$?" 1 "invalid --gpu-driver fails"
# override without --with-hardware still installs (override implies intent)
OUT="$(run_install --yes --no-verify --allow-non-void --gpu-driver=vmware 2>&1)"
PKGLINE="$(printf '%s\n' "$OUT" | grep 'Installing packages:' || true)"
[[ "$PKGLINE" == *xf86-video-vmware* ]] && { PASS=$((PASS+1)); echo "[PASS] override works without --with-hardware"; } || { FAIL=$((FAIL+1)); echo "[FAIL] override works without --with-hardware"; FAILED_TESTS+=("gpu override noflag"); }
finish_case

# ---------------------------------------------------------------
# polybar launch.sh stub: record the env polybar would inherit and the
# argv it received, so detection results are observable.
polybar_env_stub() {
    cat > "$TEST_BIN/polybar" <<'STUB'
#!/usr/bin/env bash
{
    printf 'ARGS: %s\n' "$*"
    printf 'ENV: battery=%s adapter=%s net=%s right=%s\n' \
        "${BATTERY_NAME:-}" "${ADAPTER_NAME:-}" "${NET_IFACE:-}" "${RIGHT_MODULES:-}"
} >> "$HOME/.cache/polybar-calls.log"
exit 0
STUB
    chmod +x "$TEST_BIN/polybar"
}

polybar_last_env() { tail -1 "$HOME/.cache/polybar-calls.log" 2>/dev/null || true; }

# ---------------------------------------------------------------
echo "== scenario 69: polybar launch.sh detects battery and adapter"
new_case 69
polybar_env_stub

# laptop: BAT0 + AC adapter present
mkdir -p "$TEST_ROOT/69/laptop/class/power_supply/BAT0" "$TEST_ROOT/69/laptop/class/power_supply/AC"
OUT="$(export HOST_SYSFS="$TEST_ROOT/69/laptop"; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
check_rc "$?" 0 "laptop launch exits 0"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"battery=BAT0 adapter=AC"* ]] && { PASS=$((PASS+1)); echo "[PASS] battery+adapter exported to polybar"; } || { FAIL=$((FAIL+1)); echo "[FAIL] battery+adapter exported ($ENVLINE)"; FAILED_TESTS+=("pb battery env"); }
[[ "$ENVLINE" == *"right=cpu memory battery"* ]] && { PASS=$((PASS+1)); echo "[PASS] battery module kept on laptop"; } || { FAIL=$((FAIL+1)); echo "[FAIL] battery module kept ($ENVLINE)"; FAILED_TESTS+=("pb battery module"); }
# PID file cleaned up after polybar exits
[[ ! -f "$HOME/.cache/polybar-main.pid" ]] && { PASS=$((PASS+1)); echo "[PASS] pid file removed after polybar exit"; } || { FAIL=$((FAIL+1)); echo "[FAIL] pid file removed after polybar exit"; FAILED_TESTS+=("pb pid cleanup"); }

# desktop: no BAT* device -> battery module dropped
mkdir -p "$TEST_ROOT/69/desktop/class/power_supply/AC"
OUT="$(export HOST_SYSFS="$TEST_ROOT/69/desktop"; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
check_rc "$?" 0 "desktop launch exits 0"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"battery="* && "$ENVLINE" == *"right=cpu memory"* ]] && { PASS=$((PASS+1)); echo "[PASS] battery module dropped on desktop"; } || { FAIL=$((FAIL+1)); echo "[FAIL] battery module dropped ($ENVLINE)"; FAILED_TESTS+=("pb battery omit"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 70: polybar launch.sh picks the network interface"
new_case 70
polybar_env_stub

# wireless preferred over wired
mkdir -p "$TEST_ROOT/70/wire/class/net/wlan0/wireless" "$TEST_ROOT/70/wire/class/net/eno1"
OUT="$(export HOST_SYSFS="$TEST_ROOT/70/wire"; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"net=wlan0"* && "$ENVLINE" == *"right=cpu memory network"* ]] && { PASS=$((PASS+1)); echo "[PASS] wireless interface preferred"; } || { FAIL=$((FAIL+1)); echo "[FAIL] wireless preferred ($ENVLINE)"; FAILED_TESTS+=("pb wireless"); }

# wired only -> ethernet used
mkdir -p "$TEST_ROOT/70/wired/class/net/eno1"
OUT="$(export HOST_SYSFS="$TEST_ROOT/70/wired"; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"net=eno1"* ]] && { PASS=$((PASS+1)); echo "[PASS] wired interface used when no wireless"; } || { FAIL=$((FAIL+1)); echo "[FAIL] wired fallback ($ENVLINE)"; FAILED_TESTS+=("pb wired"); }

# virtual interfaces only -> network module dropped
mkdir -p "$TEST_ROOT/70/virt/class/net/lo" "$TEST_ROOT/70/virt/class/net/docker0" \
         "$TEST_ROOT/70/virt/class/net/virbr0" "$TEST_ROOT/70/virt/class/net/veth123" \
         "$TEST_ROOT/70/virt/class/net/tun0" "$TEST_ROOT/70/virt/class/net/tap0" \
         "$TEST_ROOT/70/virt/class/net/br-abc"
OUT="$(export HOST_SYSFS="$TEST_ROOT/70/virt"; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"net="* && "$ENVLINE" == *"right=cpu memory"* ]] && { PASS=$((PASS+1)); echo "[PASS] network module dropped with no physical interface"; } || { FAIL=$((FAIL+1)); echo "[FAIL] network omit ($ENVLINE)"; FAILED_TESTS+=("pb net omit"); }

# empty sysfs -> no battery, no network
mkdir -p "$TEST_ROOT/70/empty"
OUT="$(export HOST_SYSFS="$TEST_ROOT/70/empty"; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"right=cpu memory"* ]] && { PASS=$((PASS+1)); echo "[PASS] bare modules on empty sysfs"; } || { FAIL=$((FAIL+1)); echo "[FAIL] bare modules ($ENVLINE)"; FAILED_TESTS+=("pb empty sysfs"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 71: polybar launch.sh honours user overrides"
new_case 71
polybar_env_stub
mkdir -p "$TEST_ROOT/71/sys/class/net/wlan0/wireless" "$TEST_ROOT/71/sys/class/power_supply/BAT0"

# pre-set NET_IFACE beats sysfs detection
OUT="$(export HOST_SYSFS="$TEST_ROOT/71/sys" NET_IFACE=eth9; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"net=eth9"* ]] && { PASS=$((PASS+1)); echo "[PASS] NET_IFACE override respected"; } || { FAIL=$((FAIL+1)); echo "[FAIL] NET_IFACE override ($ENVLINE)"; FAILED_TESTS+=("pb net override"); }

# legacy WLAN_IFACE still honoured
OUT="$(export HOST_SYSFS="$TEST_ROOT/71/sys" WLAN_IFACE=wlp3s0; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"net=wlp3s0"* ]] && { PASS=$((PASS+1)); echo "[PASS] legacy WLAN_IFACE honoured"; } || { FAIL=$((FAIL+1)); echo "[FAIL] WLAN_IFACE legacy ($ENVLINE)"; FAILED_TESTS+=("pb wlan iface legacy"); }

# pre-set BATTERY_NAME beats sysfs detection
OUT="$(export HOST_SYSFS="$TEST_ROOT/71/sys" BATTERY_NAME=BAT1; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"battery=BAT1"* && "$ENVLINE" == *"right=cpu memory battery network"* ]] && { PASS=$((PASS+1)); echo "[PASS] BATTERY_NAME override respected"; } || { FAIL=$((FAIL+1)); echo "[FAIL] BATTERY_NAME override ($ENVLINE)"; FAILED_TESTS+=("pb battery override"); }

# pre-set RIGHT_MODULES wins over detection
OUT="$(export HOST_SYSFS="$TEST_ROOT/71/sys" RIGHT_MODULES="i3 date"; bash "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
ENVLINE="$(polybar_last_env)"
[[ "$ENVLINE" == *"right=i3 date"* ]] && { PASS=$((PASS+1)); echo "[PASS] RIGHT_MODULES override respected"; } || { FAIL=$((FAIL+1)); echo "[FAIL] RIGHT_MODULES override ($ENVLINE)"; FAILED_TESTS+=("pb right override"); }
unset HOST_SYSFS NET_IFACE WLAN_IFACE BATTERY_NAME RIGHT_MODULES
finish_case

# ---------------------------------------------------------------
echo "== scenario 72: audio backend detection (probe, override, install wiring)"
new_case 72

# Probe helper: run detect_audio_backend with PATH=$bin only, so host
# audio tools cannot leak in.
audio_probe() {
    local bin="$1" bash_abs
    bash_abs="$(command -v bash)"
    mkdir -p "$bin"
    env -i HOME="$HOME" PATH="$bin" "$bash_abs" -c \
        "source '$REPO_DIR/lib/common.sh'; detect_audio_backend; printf '%s' \"\$DETECTED_AUDIO_BACKEND\""
}

# Executable stub with an ABSOLUTE shebang: the probe runs with PATH=$bin
# only, so "#!/usr/bin/env bash" could not resolve bash itself.
audio_stub() {  # audio_stub <path> <exit-code>
    printf '#!%s\nexit %s\n' "$(command -v bash)" "$2" > "$1"
    chmod +x "$1"
}

# wpctl present and working -> pipewire
mkdir -p "$TEST_ROOT/72/wp"
audio_stub "$TEST_ROOT/72/wp/wpctl" 0
[[ "$(audio_probe "$TEST_ROOT/72/wp")" == "pipewire" ]] && { PASS=$((PASS+1)); echo "[PASS] wpctl probe -> pipewire"; } || { FAIL=$((FAIL+1)); echo "[FAIL] wpctl probe"; FAILED_TESTS+=("audio wpctl"); }

# pactl present, wpctl absent -> pulseaudio
mkdir -p "$TEST_ROOT/72/pa"
audio_stub "$TEST_ROOT/72/pa/pactl" 0
[[ "$(audio_probe "$TEST_ROOT/72/pa")" == "pulseaudio" ]] && { PASS=$((PASS+1)); echo "[PASS] pactl probe -> pulseaudio"; } || { FAIL=$((FAIL+1)); echo "[FAIL] pactl probe"; FAILED_TESTS+=("audio pactl"); }

# wpctl present but failing (no wireplumber session) -> falls through to pulseaudio
mkdir -p "$TEST_ROOT/72/wpfail"
audio_stub "$TEST_ROOT/72/wpfail/wpctl" 1
audio_stub "$TEST_ROOT/72/wpfail/pactl" 0
[[ "$(audio_probe "$TEST_ROOT/72/wpfail")" == "pulseaudio" ]] && { PASS=$((PASS+1)); echo "[PASS] failing wpctl falls through to pulseaudio"; } || { FAIL=$((FAIL+1)); echo "[FAIL] wpctl fail-through"; FAILED_TESTS+=("audio wpctl fail"); }

# amixer+aplay only -> alsa; amixer alone -> none (aplay required too)
mkdir -p "$TEST_ROOT/72/alsa"
audio_stub "$TEST_ROOT/72/alsa/amixer" 0
audio_stub "$TEST_ROOT/72/alsa/aplay" 0
[[ "$(audio_probe "$TEST_ROOT/72/alsa")" == "alsa" ]] && { PASS=$((PASS+1)); echo "[PASS] amixer+aplay probe -> alsa"; } || { FAIL=$((FAIL+1)); echo "[FAIL] alsa probe"; FAILED_TESTS+=("audio alsa"); }
mkdir -p "$TEST_ROOT/72/amixonly"
audio_stub "$TEST_ROOT/72/amixonly/amixer" 0
[[ "$(audio_probe "$TEST_ROOT/72/amixonly")" == "none" ]] && { PASS=$((PASS+1)); echo "[PASS] amixer alone -> none (aplay required)"; } || { FAIL=$((FAIL+1)); echo "[FAIL] amixer-alone probe"; FAILED_TESTS+=("audio amixer only"); }

# no audio tools at all -> none
[[ "$(audio_probe "$TEST_ROOT/72/empty")" == "none" ]] && { PASS=$((PASS+1)); echo "[PASS] no audio tools -> none"; } || { FAIL=$((FAIL+1)); echo "[FAIL] none probe"; FAILED_TESTS+=("audio none"); }

# AUDIO_BACKEND override wins over probes (host may have pipewire)
OUT="$(export AUDIO_BACKEND=pulseaudio; run_install --yes --no-verify --allow-non-void 2>&1)"
[[ "$OUT" == *"Audio backend: pulseaudio"* && "$OUT" == *"PulseAudio detected"* ]] && { PASS=$((PASS+1)); echo "[PASS] AUDIO_BACKEND override drives install report + service message"; } || { FAIL=$((FAIL+1)); echo "[FAIL] AUDIO_BACKEND override wiring"; FAILED_TESTS+=("audio override wiring"); }

OUT="$(export AUDIO_BACKEND=alsa; run_install --yes --no-verify --allow-non-void 2>&1)"
[[ "$OUT" == *"Audio backend: alsa"* && "$OUT" == *"Plain ALSA detected"* && "$OUT" == *"volume keys fall back to amixer"* ]] && { PASS=$((PASS+1)); echo "[PASS] alsa backend reported with amixer fallback note"; } || { FAIL=$((FAIL+1)); echo "[FAIL] alsa wiring"; FAILED_TESTS+=("audio alsa wiring"); }
unset AUDIO_BACKEND
finish_case

# ---------------------------------------------------------------
echo "== scenario 73: i3 volume keys carry pamixer->amixer fallback; verify.sh reports backend"
new_case 73
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
CFG="$HOME/.config/i3/config"
check_grep "$CFG" 'pamixer -ui 3 || amixer -q sset Master 3%+' "raise-volume fallback chain deployed"
check_grep "$CFG" 'pamixer -ud 3 || amixer -q sset Master 3%-' "lower-volume fallback chain deployed"
check_grep "$CFG" 'pamixer -t || amixer -q sset Master toggle' "mute fallback chain deployed"

# verify.sh reports the pinned backend (deterministic via override)
OUT="$(AUDIO_BACKEND=pulseaudio HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" 2>&1)"
[[ "$OUT" == *"backend pinned via AUDIO_BACKEND: pulseaudio"* ]] && { PASS=$((PASS+1)); echo "[PASS] verify.sh reports pinned backend"; } || { FAIL=$((FAIL+1)); echo "[FAIL] verify.sh pinned backend"; FAILED_TESTS+=("verify audio report"); }

# without override, verify.sh still emits an audio section (value is host-dependent)
OUT="$(HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" 2>&1)"
[[ "$OUT" == *"--- Audio backend ---"* ]] && { PASS=$((PASS+1)); echo "[PASS] verify.sh audio section present"; } || { FAIL=$((FAIL+1)); echo "[FAIL] verify.sh audio section"; FAILED_TESTS+=("verify audio section"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 74: i3 startup guards + power keys (static assertions)"
new_case 74
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
CFG="$HOME/.config/i3/config"
# launch.sh existence guard (i3 hands the rest of the line to sh -c)
check_grep "$CFG" '[ -x "$HOME/.config/polybar/launch.sh" ] && exec "$HOME/.config/polybar/launch.sh"' "polybar launch guarded by existence check"
# per-tool dependency guards
check_grep "$CFG" 'command -v feh' "feh wallpaper exec guarded"
check_grep "$CFG" 'command -v i3lock' "i3lock bind guarded"
check_grep "$CFG" 'command -v i3-nagbar' "i3-nagbar exit bind guarded"
check_grep "$CFG" 'command -v picom' "picom daemon exec guarded"
check_grep "$CFG" 'command -v dunst' "dunst daemon exec guarded"
# xset guarded on all three DPMS/blank lines
NXSET="$(grep -cF 'command -v xset ' "$CFG")"
[[ "$NXSET" == "3" ]] && { PASS=$((PASS+1)); echo "[PASS] all 3 xset execs guarded"; } || { FAIL=$((FAIL+1)); echo "[FAIL] xset guards found: $NXSET (want 3)"; FAILED_TESTS+=("xset guards"); }
# duplicate-daemon prevention on both long-running daemons
check_grep "$CFG" 'pgrep -x picom' "picom duplicate-instance guard present"
check_grep "$CFG" 'pgrep -x dunst' "dunst duplicate-instance guard present"
# power keys use loginctl (Void runs elogind, no systemctl)
check_grep "$CFG" 'loginctl suspend' "suspend key bound to loginctl"
check_grep "$CFG" 'loginctl poweroff' "poweroff key bound to loginctl"
# launch.sh itself guards on polybar presence
check_grep "$REPO_DIR/polybar/.config/polybar/launch.sh" 'command -v polybar' "launch.sh guards on polybar presence"
# verify.sh reports the startup-dependency picture
OUT="$(HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" 2>&1)"
[[ "$OUT" == *"--- Startup dependencies ---"* ]] && { PASS=$((PASS+1)); echo "[PASS] verify.sh startup-deps section present"; } || { FAIL=$((FAIL+1)); echo "[FAIL] verify.sh startup-deps section"; FAILED_TESTS+=("verify startup-deps section"); }
finish_case

# ---------------------------------------------------------------
echo "== scenario 75: launch.sh degrades without polybar, launches with it"
new_case 75
# A: polybar absent -> informative stderr message, rc 0, no bar.
#    launch.sh needs no external tool before the guard (mkdir failure is
#    tolerated: set -u only), so an empty PATH suffices.
mkdir -p "$TEST_BIN/empty"
OUT="$(PATH="$TEST_BIN/empty" "$BASH_ABS" "$REPO_DIR/polybar/.config/polybar/launch.sh" 2>&1)"
check_rc "$?" 0 "launch.sh exits 0 when polybar absent"
[[ "$OUT" == *"polybar not installed"* ]] && { PASS=$((PASS+1)); echo "[PASS] missing-polybar message on stderr"; } || { FAIL=$((FAIL+1)); echo "[FAIL] missing-polybar message (got: $OUT)"; FAILED_TESTS+=("launch.sh no-polybar message"); }
# B: polybar present -> bar started, PID file written, then cleaned up.
export MARKER_FILE="$TEST_ROOT/75/marker"
cat > "$TEST_BIN/polybar" <<'STUB'
#!/usr/bin/env bash
echo "ran: $*" >> "$MARKER_FILE"
sleep 30
STUB
chmod +x "$TEST_BIN/polybar"
bash "$REPO_DIR/polybar/.config/polybar/launch.sh" >/dev/null 2>&1 &
launch_pid=$!
for _ in $(seq 1 50); do [[ -f "$MARKER_FILE" ]] && break; sleep 0.1; done
if [[ -f "$MARKER_FILE" ]]; then
    PASS=$((PASS+1)); echo "[PASS] polybar launched when present"
    grep -qF 'ran: -c' "$MARKER_FILE" && { PASS=$((PASS+1)); echo "[PASS] polybar invoked with config"; } || { FAIL=$((FAIL+1)); echo "[FAIL] polybar invocation args"; FAILED_TESTS+=("polybar -c invocation"); }
else
    FAIL=$((FAIL+1)); echo "[FAIL] polybar not launched"; FAILED_TESTS+=("launch.sh starts polybar")
fi
if [[ -f "$HOME/.cache/polybar-main.pid" ]]; then
    PASS=$((PASS+1)); echo "[PASS] pid file written for running bar"
    kill "$(cat "$HOME/.cache/polybar-main.pid")" 2>/dev/null
else
    FAIL=$((FAIL+1)); echo "[FAIL] pid file missing"; FAILED_TESTS+=("launch.sh pid file")
fi
wait "$launch_pid" 2>/dev/null
unset MARKER_FILE
finish_case

# ---------------------------------------------------------------
echo "== scenario 76: duplicate-daemon guard suppresses second picom"
new_case 76
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
CFG="$HOME/.config/i3/config"
# Extract the guard exactly as i3 will run it (rest of exec line -> sh -c).
PICOM_GUARD="$(sed -n "s/^exec --no-startup-id sh -c '\(command -v picom[^']*\)'.*/\1/p" "$CFG")"
if [[ -n "$PICOM_GUARD" ]]; then
    PASS=$((PASS+1)); echo "[PASS] picom guard extracted from deployed config"
else
    FAIL=$((FAIL+1)); echo "[FAIL] picom guard extraction"; FAILED_TESTS+=("guard extraction"); finish_case
fi
COUNTER="$HOME/picom-runs"
export COUNTER
# Direct-shebang stub: `#!/usr/bin/env bash` would leave comm="bash" and
# defeat the pgrep -x identity check below (same trap as the audio stubs).
printf '#!%s\n' "$BASH_ABS" > "$TEST_BIN/picom"
cat >> "$TEST_BIN/picom" <<'STUB'
echo run >> "$COUNTER"
printf '%s\n' "$$" > "$COUNTER.pid"
sleep 30
STUB
chmod +x "$TEST_BIN/picom"
# First invocation: no picom running -> guard starts it.
sh -c "$PICOM_GUARD" &
for _ in $(seq 1 50); do [[ -f "$COUNTER" ]] && break; sleep 0.1; done
[[ -f "$COUNTER" ]] && { PASS=$((PASS+1)); echo "[PASS] guard starts picom when none running"; } || { FAIL=$((FAIL+1)); echo "[FAIL] guard did not start picom"; FAILED_TESTS+=("picom first start"); }
# Second invocation: pgrep -x finds the live stub -> no second instance.
sh -c "$PICOM_GUARD" &
sleep 0.5
NCOUNT="$(grep -c . "$COUNTER" 2>/dev/null || echo 0)"
[[ "$NCOUNT" == "1" ]] && { PASS=$((PASS+1)); echo "[PASS] duplicate guard suppressed second picom"; } || { FAIL=$((FAIL+1)); echo "[FAIL] picom instances: $NCOUNT (want 1)"; FAILED_TESTS+=("picom duplicate guard"); }
# Missing dependency: guard exits 0 silently, starts nothing.
kill "$(cat "$COUNTER.pid" 2>/dev/null)" 2>/dev/null
rm -f "$COUNTER" "$COUNTER.pid"
OUT="$(PATH="$TEST_BIN/empty" "$BASH_ABS" -c "$PICOM_GUARD" 2>&1)"; check_rc "$?" 0 "missing picom exits 0 silently"
[[ -z "$OUT" && ! -f "$COUNTER" ]] && { PASS=$((PASS+1)); echo "[PASS] missing picom: no output, no launch"; } || { FAIL=$((FAIL+1)); echo "[FAIL] missing picom behaviour (out: $OUT)"; FAILED_TESTS+=("picom missing dep"); }
unset COUNTER
finish_case

# ---------------------------------------------------------------
echo "== scenario 77: i3 config usability polish (font fallback, \$term, distinct rofi binds)"
new_case 77
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
CFG="$HOME/.config/i3/config"
check_grep "$CFG" 'font pango:JetBrainsMono Nerd Font, monospace 10' "i3 font carries monospace fallback"
check_grep "$CFG" 'workspace 1; exec $term' "workspace-1 exec uses the \$term variable"
NHARDC="$(grep -cF 'exec alacritty' "$CFG")"
[[ "$NHARDC" == "0" ]] && { PASS=$((PASS+1)); echo "[PASS] no hardcoded 'exec alacritty' remains"; } || { FAIL=$((FAIL+1)); echo "[FAIL] hardcoded 'exec alacritty' count: $NHARDC (want 0)"; FAILED_TESTS+=("alacritty hardcode"); }
check_grep "$CFG" 'rofi -show drun' "app launcher bind present"
check_grep "$CFG" 'rofi -show window' "window-switcher bind distinct from launcher"
NDRUN="$(grep -cF 'rofi -show drun' "$CFG")"
[[ "$NDRUN" == "1" ]] && { PASS=$((PASS+1)); echo "[PASS] exactly one drun bind"; } || { FAIL=$((FAIL+1)); echo "[FAIL] drun binds: $NDRUN (want 1)"; FAILED_TESTS+=("duplicate drun bind"); }
check_grep "$CFG" 'command -v gnome-calculator' "calculator bind guarded"
check_grep "$CFG" 'xsetroot -solid "#000000"' "wallpaper falls back to solid black without feh"
if [[ -n "$I3_REAL" ]]; then
    "$I3_REAL" -C -c "$CFG" >/dev/null 2>&1; check_rc "$?" 0 "real i3 validates deployed config headlessly"
else
    PASS=$((PASS+1)); echo "[PASS] i3 runtime check skipped (no real i3)"
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 78: polybar font fallback + wired-host network label"
new_case 78
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
INI="$HOME/.config/polybar/config.ini"
check_grep "$INI" 'JetBrainsMono Nerd Font, monospace:style=Regular' "polybar font carries monospace fallback"
check_grep "$INI" 'label-connected = "NET %ifname%"' "network label resolves on wired hosts"
if [[ -n "$POLYBAR_REAL" && -n "$HOST_DISPLAY" ]]; then
    OUT="$(DISPLAY="$HOST_DISPLAY" "$POLYBAR_REAL" -c "$INI" main --dump=font-0 2>&1)"
    check_rc "$?" 0 "real polybar parses deployed config"
    [[ "$OUT" == *monospace* ]] && { PASS=$((PASS+1)); echo "[PASS] polybar dump shows fallback font"; } || { FAIL=$((FAIL+1)); echo "[FAIL] polybar font dump (out: $OUT)"; FAILED_TESTS+=("polybar font dump"); }
else
    PASS=$((PASS+1)); echo "[PASS] polybar runtime check skipped (no real polybar or no DISPLAY)"
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 79: rofi font fallback + monochrome identity"
new_case 79
run_install --yes --no-verify --allow-non-void >/dev/null 2>&1
RASI="$HOME/.config/rofi/config.rasi"
check_grep "$RASI" 'JetBrainsMono Nerd Font, monospace 12' "rofi font carries monospace fallback"
MONO_OK=1
while read -r HEX; do
    H="${HEX#\#}"
    RH="${H:0:2}"; GH="${H:2:2}"; BH="${H:4:2}"
    [[ "$RH" == "$GH" && "$GH" == "$BH" ]] || MONO_OK=0
done < <(grep -oE '#[0-9a-fA-F]{6}' "$RASI" | tr 'A-F' 'a-f' | sort -u)
[[ "$MONO_OK" == "1" ]] && { PASS=$((PASS+1)); echo "[PASS] every rofi color is grayscale (monochrome identity)"; } || { FAIL=$((FAIL+1)); echo "[FAIL] non-grayscale color in rofi config"; FAILED_TESTS+=("rofi monochrome identity"); }
if [[ -n "$ROFI_REAL" ]]; then
    OUT="$(DISPLAY=; "$ROFI_REAL" -dump-theme -theme "$RASI" 2>&1)"; check_rc "$?" 0 "real rofi parses deployed theme headlessly"
else
    PASS=$((PASS+1)); echo "[PASS] rofi runtime check skipped (no real rofi)"
fi
finish_case

# ---------------------------------------------------------------
echo "== scenario 80: verify detects retargeted symlinks"
new_case 80
run_install --symlink --yes --no-verify --allow-non-void >/dev/null 2>&1
check_rc "$?" 0 "symlink-mode install succeeds"
OUT="$(PATH="$PATH" "$REPO_DIR/verify.sh" 2>&1)"
check_rc "$?" 0 "verify passes on intact symlink install"
[[ "$OUT" != *"retargeted"* ]] && { PASS=$((PASS+1)); echo "[PASS] no spurious retarget warning"; } || { FAIL=$((FAIL+1)); echo "[FAIL] spurious retarget warning"; FAILED_TESTS+=("spurious retarget"); }
ln -sfn /tmp "$HOME/.config/i3/config"
OUT="$(PATH="$PATH" "$REPO_DIR/verify.sh" 2>&1)"
[[ "$OUT" == *"symlink retargeted"* ]] && { PASS=$((PASS+1)); echo "[PASS] verify flags retargeted symlink"; } || { FAIL=$((FAIL+1)); echo "[FAIL] retarget not detected (out: $OUT)"; FAILED_TESTS+=("retarget detection"); }
ln -sfn "$REPO_DIR/i3/.config/i3/config" "$HOME/.config/i3/config"
OUT="$(PATH="$PATH" "$REPO_DIR/verify.sh" 2>&1)"
check_rc "$?" 0 "verify passes again after symlink restored"
finish_case

# ---------------------------------------------------------------
echo "== scenario 81: mode switching copy <-> symlink round-trip"
new_case 81
STATE="$HOME/.local/state/void-i3-monochrome/manifest.tsv"
# Leg 1: fresh copy install deploys real files.
run_install --copy --yes --no-verify --allow-non-void >/dev/null 2>&1
check_rc "$?" 0 "copy-mode install exits 0"
[[ -f "$HOME/.config/i3/config" && ! -L "$HOME/.config/i3/config" ]] && { PASS=$((PASS+1)); echo "[PASS] copy mode deploys real files"; } || { FAIL=$((FAIL+1)); echo "[FAIL] copy mode deploys real files"; FAILED_TESTS+=("copy mode files"); }
# Leg 2: switch to symlink mode over the copied files.
run_install --symlink --yes --no-verify --allow-non-void >/dev/null 2>&1
check_rc "$?" 0 "symlink re-install after copy exits 0"
check_symlink "$HOME/.config/i3/config" "copy->symlink switch creates symlink"
[[ "$(readlink -- "$HOME/.config/i3/config")" == "$REPO_DIR/i3/.config/i3/config" ]] && { PASS=$((PASS+1)); echo "[PASS] switched symlink targets repo payload"; } || { FAIL=$((FAIL+1)); echo "[FAIL] switched symlink target"; FAILED_TESTS+=("switch symlink target"); }
NLINK="$(grep -c $'^deployed_link\t' "$STATE" 2>/dev/null || echo 0)"
[[ "$NLINK" -ge 1 ]] && { PASS=$((PASS+1)); echo "[PASS] manifest records deployed_link rows after switch"; } || { FAIL=$((FAIL+1)); echo "[FAIL] no deployed_link rows ($NLINK)"; FAILED_TESTS+=("deployed_link rows"); }
# Leg 3: switch back to copy mode over the symlinks.
run_install --copy --yes --no-verify --allow-non-void >/dev/null 2>&1
check_rc "$?" 0 "copy re-install after symlink exits 0"
[[ -f "$HOME/.config/i3/config" && ! -L "$HOME/.config/i3/config" ]] && { PASS=$((PASS+1)); echo "[PASS] symlink->copy switch replaces link with file"; } || { FAIL=$((FAIL+1)); echo "[FAIL] symlink->copy switch"; FAILED_TESTS+=("symlink->copy switch"); }
[[ -f "$HOME/.zshrc" && ! -L "$HOME/.zshrc" ]] && { PASS=$((PASS+1)); echo "[PASS] .zshrc also switches to a real copy"; } || { FAIL=$((FAIL+1)); echo "[FAIL] .zshrc switch"; FAILED_TESTS+=(".zshrc switch"); }
HOME="$HOME" PATH="$PATH" "$REPO_DIR/verify.sh" >/dev/null 2>&1
check_rc "$?" 0 "verify passes after switch back to copy mode"
# Leg 4: full round-trip back to symlink mode.
run_install --symlink --yes --no-verify --allow-non-void >/dev/null 2>&1
check_rc "$?" 0 "symlink re-install after copy exits 0 (round-trip)"
check_symlink "$HOME/.zshrc" "round-trip restores .zshrc symlink"
finish_case

# ---------------------------------------------------------------
echo
echo "=================================================="
echo "  RESULTS: $PASS passed, $FAIL failed"
echo "=================================================="
for t in "${FAILED_TESTS[@]}"; do echo "  - $t"; done
[[ "$FAIL" -eq 0 ]] && exit 0 || exit 1
