# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Containerized Claude Code development environment ("ccbox") running in rootless Podman. This is the Ubuntu variant — a fork of [guimou/ccbox](https://github.com/guimou/ccbox) (Fedora 43 base) rebased on `ubuntu:26.04`. **`TECH_CHOICES.md` is the ADR documenting every decision in the Dockerfile** (package mappings, pinned binaries, browser strategy, known gaps) — read it before changing the image, and update it when you do.

There is no application code and no test suite. The deliverables are a container image and bash launcher scripts. Verification means building the image and smoke-testing inside it; `shellcheck` is the only linter that applies (`shellcheck ccbox ccbox-bwrap init-firewall.sh ccbox-tmux-monitor.sh`).

## Commands

```bash
./ccbox --build                    # Build image locally (tags ccbox:latest)
./ccbox --build --claude-version X # Build with pinned Claude Code version
./ccbox --local                    # Run using locally-built image
./ccbox                            # Pull from ghcr.io/abdelhousni/ccbox-ubuntu and run
./ccbox --with-firewall            # Enable network restrictions (default: off)
./ccbox --with-teams --with-tmux   # Agent teams with tmux split panes
./ccbox --no-clipboard             # Disable clipboard/display mounts
./ccbox --no-github                # Skip GitHub token injection
./ccbox --list-sessions            # List running containers for this project
./ccbox --persist-config           # Mount ~/.claude.json rw (default: ephemeral copy)
./ccbox -- --version               # Pass args through to claude
DEBUG=1 ./ccbox                    # Print the full podman run command
./ccbox-bwrap                      # No container: bubblewrap sandbox on the host
```

Smoke test after a rebuild (from TECH_CHOICES.md): `claude --version`, `llm --version`, `agentsview --help`, `shot-scraper shot https://example.com` inside the container.

Claude Code version resolution: `--claude-version` flag > `CLAUDE_VERSION` file > latest. The version doubles as the image tag.

## Architecture

Three components:

### `ccbox` — host launcher (single bash script)

Everything host-side lives here: argument parsing, image pull/build, and assembly of the `podman run` command. Key mechanics that span the whole script:

- **Project isolation**: each workspace gets `~/.claude/ccbox-projects/{name}_{md5-of-path:0:8}/` on the host, holding per-project history, todos, plans, plugins, etc. These are mounted individually over `/home/claude/.claude/...` alongside *shared* global files (settings, credentials, CLAUDE.md, skills, agents). Adding a new Claude config path means touching three places: `ensure_global_config()` or `setup_project_dirs()`, the `PODMAN_ARGS` mount list, and the Dockerfile's `mkdir` of `/home/claude/.claude/{...}` (mount points must pre-exist with correct ownership).
- **Multi-session**: container names are `ccbox-{project}-{pathhash}-{8-char-session-id}`, so several sessions share one project data dir.
- **SELinux**: `vol_flag()` appends `:z` on Linux, nothing on macOS (Podman VM virtiofs). Harmless on non-SELinux hosts like Ubuntu — kept deliberately.
- **GitHub auth**: token auto-detected from host `gh auth token` and injected as `GH_TOKEN`/`GITHUB_TOKEN` env vars (no files mounted). The image's git credential helper reads `$GH_TOKEN`.
- **npm global mount**: host prefix from `npm config get prefix` mounted read-only at `/home/claude/.npm-global`; system prefixes (`/usr`, `/usr/local`) are refused.
- **Launch command**: plain `claude` normally; wrapped in `tmux new-session` for `--with-tmux` (plus `ccbox-tmux-monitor.sh`, which kills orphaned teammate panes); prefixed with `sudo init-firewall.sh &&` when the firewall is on.
- **Ephemeral config**: `~/.claude.json` is mounted as a throwaway `mktemp` copy by default (agent writes never reach the host file); `--persist-config` restores the rw mount. Because cleanup must run after podman exits, the script ends with `podman run … || STATUS=$?` rather than `exec`.

### `ccbox-bwrap` — host bubblewrap sandbox (no container)

Standalone script (see ADR-002 in TECH_CHOICES.md; adapted from blog.senko.net/sandboxing-ai-agents-in-linux). Runs the *host's* `claude` in a bwrap jail: `/usr` + selected `/etc` read-only (`--ro-bind-try` skips missing paths; `/bin` etc. are merged-usr `--symlink`s), rw only for `~/.claude`, `~/.cache`, `$PWD`; `~/.claude.json` injected via fd (`--file 3`) so it's always ephemeral. Launches `claude --dangerously-skip-permissions` by default — the sandbox is the boundary (`--no-skip-permissions` opts out). Shares the host network: no firewall in this mode. GitHub token injection mirrors `ccbox` (env vars from `gh auth token`).

### `Dockerfile` — the image

Structured in two layers:

- **Root layer**: apt packages from `os-packages.txt`, then pinned amd64 binaries for tools with no apt package — kubectl (tracks latest 1.33 patch), helm (`ARG HELM_VERSION`), Go yq (`ARG YQ_VERSION`; the apt `yq` is the incompatible Python wrapper). pip dev tools (`--break-system-packages`), npm global tools, Playwright's apt deps.
- **User layer** (`USER claude`, UID 1000 for `--userns=keep-id`): rustup, Claude Code installer, Simon Willison's tool suite via `uv tool install` (isolated venvs — `llm`, `files-to-prompt`, `sqlite-utils`, `datasette`, `shot-scraper`, `agentsview`, etc.).

**Browser**: Ubuntu's chromium is snap-only (unusable in containers), so `shot-scraper install` downloads Playwright Chromium into `~/.cache/ms-playwright`; a stable symlink `~/.local/bin/ccbox-chromium` is exposed via `CHROME_PATH` and `~/.playwright-mcp-config.json` (with `--no-sandbox --disable-dev-shm-usage`). shot-scraper and the Playwright MCP share this one browser.

**Firewall**: `init-firewall.sh` runs *inside* the container at startup (passwordless sudo, needs `NET_ADMIN`/`NET_RAW` caps added by the launcher). It resolves `firewall-domains.txt` into an ipset, adds GitHub's published CIDRs, and sets default-DROP iptables policies. Default is firewall **off**.

## Configuration Files

- `os-packages.txt` — apt packages, one per line (Ubuntu names; see the Fedora→Ubuntu mapping table in TECH_CHOICES.md). Note `fd-find` installs as `fdfind`; the Dockerfile symlinks it to `fd`.
- `firewall-domains.txt` — firewall allowlist. Runtime `llm install <plugin>` / `uvx` need the PyPI entries; using `llm` with a non-Anthropic provider requires adding that provider's domain.
- `CLAUDE_VERSION` — pins the Claude Code version for builds and image tags.

Changes to any of these require an image rebuild (`./ccbox --build`).

## CI/CD

`.github/workflows/release.yml` triggers on pushes to `main` touching image-related files: it computes a tag (`vX.Y.Z` if CLAUDE_VERSION changed, else `vX.Y.Z-N` suffix), calls `build-and-push.yml`, and creates a GitHub release.

Images are pushed to `ghcr.io/abdelhousni/ccbox-ubuntu` using the workflow's built-in `GITHUB_TOKEN` (`packages: write`) — no registry secrets to configure. The GHCR package must be set to **public** (one-time, after the first push) for unauthenticated `./ccbox` pulls to work.

## Known Constraints

- Pinned binary URLs (kubectl/helm/yq) and the Playwright browser are **amd64-only**; arm64 (e.g. Apple Silicon local builds) is future work.
- Helm is v4; if a chart workflow breaks on Helm 4 CLI behavior, rebuild with `--build-arg HELM_VERSION=v3.19.x`.
- `ubuntu:26.04` is minimal: `sudo`, `curl`, `ca-certificates`, `gnupg` are explicit in `os-packages.txt`; don't remove them assuming they're in the base.

## License

Apache License 2.0
