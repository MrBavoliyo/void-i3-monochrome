# Installation, uninstall, rollback and recovery

This guide documents the three scripts in the repository root:
[`install.sh`](../install.sh), [`uninstall.sh`](../uninstall.sh) and
[`verify.sh`](../verify.sh), plus the state they rely on.

## State

Two pieces of state live under your home directory:

| Path | Purpose |
|---|---|
| `~/.local/state/void-i3-monochrome/manifest.tsv` | The installation-state manifest: transaction state, backup dirs, package ownership (`pkg_new` / `pkg_preexisted`), deployed files with sha256 and permission modes, service links. |
| `~/.local/state/void-i3-monochrome/transaction.tsv` | The write-ahead journal: one row per destructive operation, `planned` before it runs, `done` after. |

Backups go to `~/.dotfiles_backup/<timestamp>/` — one timestamped
directory per install/upgrade run. Earlier backups are preserved across
upgrades and recorded in the manifest as `backup_history`.

## install.sh

```bash
./install.sh [options]
```

### Options

| Option | Effect |
|---|---|
| *(none)* | Interactive install with defaults. |
| `--dry-run`, `-n` | Print the full plan; touch nothing. Read-only: no manifest, lock, backup or config changes. |
| `--copy` | Deploy payloads by copying files (default placement). Implies `--yes`. |
| `--symlink` | Deploy payloads as symlinks into `$HOME`. Implies `--yes`. |
| `--mode=` | Explicit placement mode (`copy` or `symlink`); overrides the interactive placement prompt. |
| `--yes`, `-y` | Non-interactive: accept defaults for every prompt. |
| `--with-optional` | Also install `PACKAGES_OPTIONAL` (zathura, zathura-pdf-mupdf, fastfetch). |
| `--with-hardware` | Also install `PACKAGES_HARDWARE` for the detected GPU (e.g. `xf86-video-intel` on Intel). |
| `--with-audio` | Install the audio stack (pipewire, wireplumber). Off by default — it may conflict with an existing audio server. |
| `--gpu-driver=` | Force a GPU driver family instead of lspci detection: `intel`, `amd`, `nvidia`, `vmware`, `virtio`, `hyperv`. |
| `--no-verify` | Skip the post-install verification step. |
| `--allow-non-void` | Continue on a non-Void host (development/testing only; the default aborts). |
| `--recover` | Recover an interrupted transaction (see below). |
| `--version`, `-v` | Print the version (`v2.4.0`, hardcoded in `install.sh`) and exit. |
| `--help`, `-h` | Usage summary. |

### What a run does

1. **Preflight.** Checks the OS (aborts on non-Void unless `--allow-non-void`), that you are not root, the required commands (`xbps-install`, `xbps-query`, `flock`, `sha256sum`, `realpath`, `find`, `sort`, `awk`, `sed`), network reachability (`ping 1.1.1.1`, warns only), and free space: ≥5 GB on `/` for packages and cache, ≥2 GB on `$HOME` for backups and deployments.
2. **Recovery gate.** If the manifest says a transaction is `in-progress`, the run stops and tells you to pass `--recover` (or confirm interactively).
3. **Lock.** An exclusive lock prevents concurrent installs.
4. **Packages.** Resolves and installs required packages with `xbps-install -S -y`, plus optional/hardware/audio sets when requested. Existing packages are snapshotted as `pkg_preexisted`; net-new installs are recorded as `pkg_new`.
5. **Backups.** Existing user targets are copied into a new `~/.dotfiles_backup/<timestamp>/` with `cp -a`, then each copy is verified (entry types, symlink targets, permission modes, sha256 of contents). A corrupted copy fails the install instead of silently replacing user data. Targets whose content hash and mode still match the previous manifest are skipped — no redundant backup copy, no empty backup directory.
6. **Deploy.** Payloads are copied or symlinked per placement; `~/.xinitrc` is written (`exec dbus-run-session -- i3`).
7. **Services.** Enables dbus, elogind and alsa; NetworkManager only when no conflicting manager exists; never PulseAudio. Existing service links are never overwritten.
8. **Manifest.** Every deployed file is hashed and recorded (path, sha256, mode) in `manifest.tsv`; the transaction is marked `complete`.
9. **Verify.** Runs the verification pass; on failure it offers rollback.

### Rollback and signal handling

SIGINT/SIGTERM traps roll back partial changes. On any failure the
transaction is marked `failed` and the recorded backup is restored. The
failed path still records full package classification before rolling
back, and retries/upgrades preserve prior ownership — so a net-new
package is never re-classified as pre-existing by a retry.

### Recovery

```bash
./install.sh --recover
```

Removes partial deploys, restores the recorded backup, removes service
links created by the failed transaction, and deletes the manifest. The
journal is authoritative: only targets still marked `planned` are rolled
back; completed operations stay.

## uninstall.sh

```bash
./uninstall.sh [options]
```

| Option | Effect |
|---|---|
| *(none)* | Interactive: shows what will be removed and asks for confirmation. |
| `--yes`, `-y` | Non-interactive confirmation. |
| `--remove-packages` | Also remove packages this project installed (`pkg_new`). Pre-existing packages are never touched. |
| `--dry-run`, `-n` | Print the plan; change nothing. |

The uninstaller is built strictly on the state manifest — there is no
fallback deletion. If the manifest is missing or fails strict validation
(unknown keys, bad hashes, bad modes, duplicate paths, out-of-bounds
symlink targets), it refuses to do anything. Per-target, the most recent
backup snapshot is restored; files you modified after the last install
are preserved, never overwritten. Service links are only removed when
the manifest recorded them as created by this project.

## verify.sh

```bash
./verify.sh
```

Checks, without changing anything:

- every required package is installed (and reports the probed audio backend);
- every executable in the manifest exists and is executable;
- config syntax checks (i3 parse, polybar runtime check when `DISPLAY` is set, skipped on a TTY);
- fonts resolve (`fc-match`);
- deployed files match their recorded sha256 and permission mode;
- symlinks point at their recorded targets (a retargeted link is flagged).

A mismatch usually means a missing package, a user-modified config, or a
retargeted symlink — all expected states, reported rather than "fixed".

## Notes

- `sudo` is never used for `$HOME` operations. The only privileged steps are `xbps-install` for system packages and service-link creation.
- The lock, manifest and journal live in `~/.local/state/void-i3-monochrome/`; deleting that directory makes the installer treat the next run as fresh (backups in `~/.dotfiles_backup/` remain).
- The version string is hardcoded in `install.sh` (`VERSION="v2.4.0"`) and printed by `--version` / `-v`; bump it when releasing.
