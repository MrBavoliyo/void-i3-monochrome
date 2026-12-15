# Contributing to Berserk Monochrome

Thanks for your interest in contributing! This is a personal project, but feedback and pull requests are welcome.

## Code of conduct

This project follows a simple code of conduct. By participating, you agree to:

- Be respectful and constructive in issues, reviews and discussions.
- Assume good faith; criticize ideas and code, not people.
- Keep discussions on topic and stay on the repository's rules.
- No harassment, personal attacks, or discriminatory language of any kind.

Report unacceptable behavior to the repository owner (MrBavoliyo) by opening a private issue or contacting the owner directly.

## How to contribute

1. Fork the repository.
2. Create a branch for your change.
3. Make your change, keeping the guidelines below in mind.
4. Run the checks (bash syntax, ShellCheck, test suite).
5. Open a pull request with a short description of the change.

### Reporting bugs

Open a GitHub issue and include:

- What you expected to happen, and what happened.
- The command you ran and the full output.
- Your OS (Void Linux version if known).

### Suggesting enhancements

Describe the use case first, then the proposal. For anything touching the installer, uninstaller, verifier or state manifest, read the "How it works" and "Safety guarantees" sections of the [README](README.md) first — the safety rules are deliberate.

## Setup for contributors

Requirements:

- bash, git, `sha256sum`, `awk`, `realpath`, `find`
- ShellCheck (optional but recommended: `shellcheck` or `sudo pacman -S shellcheck` on Void)
- A Linux environment (the test suite uses a temporary `HOME` and mocks, so no Void system is needed to run the tests)

Steps:

```bash
git clone https://github.com/MrBavoliyo/void-i3-monochrome.git
cd void-i3-monochrome
bash tests/run-tests.sh
```

## Guidelines

- **Language:** scripts are plain Bash; keep them portable and quote all paths.
- **Syntax:** every shell script must pass `bash -n <script>`.
- **Lint:** every shell script must pass `shellcheck -S warning <script>`.
- **Tests:** the 81-scenario suite in `tests/run-tests.sh` must pass before any change is merged. Tests use a temp `HOME` and mocked commands; do not add tests that install real packages. `tests/live-matrix.sh` is the companion live-host smoke matrix.
- **Safety:** do not weaken the safety guarantees — read-only `--dry-run`, strict manifest validation, no fallback deletion, user-modified files preserved, pre-existing packages never removed.
- **Documentation:** update the [README](README.md) when user-visible behavior changes.

## License

By contributing, you agree that your contributions will be licensed as MIT (see [LICENSE](LICENSE)).
