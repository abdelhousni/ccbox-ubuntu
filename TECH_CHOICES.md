# ADR-001: ccbox Ubuntu variant — base image migration and tool suite

**Status:** Proposed
**Date:** 2026-07-05
**Deciders:** Abdellatif (fork owner)
**Upstream:** [guimou/ccbox](https://github.com/guimou/ccbox) (Fedora 43 base)

## Context

This fork rebases ccbox from `quay.io/fedora/fedora:43` onto Ubuntu 26.04 LTS, removes
Red Hat-specific tooling (OpenShift CLI), and adds Simon Willison's CLI tool suite for
agentic engineering workflows. The launcher script, firewall model, rootless Podman
setup, and tmux agent-team machinery are kept as-is.

## Decisions

### 1. Base image: `docker.io/library/ubuntu:26.04`

Ubuntu 26.04 LTS ("Resolute Raccoon", released 2026-04-23, supported to 2031) is the
current `latest` LTS tag on Docker Hub. Chosen over `24.04` for the fresher toolchain
(Python 3.14, newer Node.js) and over `ubuntu:rolling`/`devel` for build reproducibility.

Consequences of the minimal Ubuntu base (vs Fedora's fatter base):
- `sudo`, `curl`, `ca-certificates`, `gnupg` must be installed explicitly (Fedora image ships them).
- Only `C.UTF-8` locale is present → `ENV LANG=C.UTF-8` is set.
- `DEBIAN_FRONTEND=noninteractive` is set as a build `ARG` (not `ENV`) so it doesn't leak into the runtime.

### 2. Package manager mapping (dnf → apt)

`os-packages.txt` keeps the same format; names are translated. Non-obvious mappings:

| Fedora | Ubuntu | Note |
|---|---|---|
| bind-utils | dnsutils | |
| procps-ng | procps | |
| vim-enhanced | vim | |
| nodejs-npm | nodejs + npm | distro Node (≥ 22 on 26.04) is fine for Claude Code |
| pnpm | — | not packaged; not installed (the npm global-tools layer was removed — see §5) |
| iproute | iproute2 | |
| python3-devel / -virtualenv | python3-dev / python3-venv | |
| gcc-c++ | g++ | |
| *-devel (openssl, libffi, zlib, sqlite) | libssl-dev, libffi-dev, zlib1g-dev, libsqlite3-dev | |
| xz | xz-utils | |
| ShellCheck | shellcheck | |
| openssh-clients | openssh-client | |
| sqlite / postgresql / mysql / redis | sqlite3 / postgresql-client / mysql-client / redis-tools | client-only on Ubuntu |
| fd-find | fd-find | Ubuntu binary is `fdfind` → symlink to `/usr/local/bin/fd` |
| ruff | — | not in Ubuntu repos; already covered by the existing `pip install` layer |
| alsa-plugins-pulseaudio | libasound2-plugins | medium confidence; audio is marginal in a headless container |

### 3. Tools with no apt package: pinned binaries

| Tool | Version | Source | Integrity |
|---|---|---|---|
| kubectl | latest patch of **1.33** (matches Fedora's `kubernetes1.33-client`) | `dl.k8s.io` | SHA-256 verified against published `.sha256` |
| helm | **v4.2.2** (ARG-pinned) | `get.helm.sh` | SHA-256 verified against published `.sha256sum` |
| yq (mikefarah, Go) | **v4.53.3** (ARG-pinned) | GitHub releases | pinned tag over TLS; checksum verification is future work |

⚠️ **Helm 4 caveat:** Fedora 43 shipped Helm 3.x. v4.2.2 is the current upstream latest
(verified 2026-07-05 via release redirect). If a chart workflow breaks on Helm 4 CLI
behavior, rebuild with `--build-arg HELM_VERSION=v3.19.x` (verify the exact v3 latest first).

**yq note:** Ubuntu's `yq` apt package is the Python jq-wrapper (kislyuk/yq) with different
syntax; the Go yq is installed instead to keep `yq '.a.b' file.yaml` workflows identical.

### 4. Removed: Red Hat-specific components

- **OpenShift CLI (`oc`)** — the entire `mirror.openshift.com` install block is deleted.
- **Registry default** — launcher moves from `quay.io/guimou/ccbox` to `ghcr.io/abdelhousni/ccbox-ubuntu`.
  CI pushes there via the workflows' built-in `GITHUB_TOKEN` (no registry secrets).

Kept deliberately: SELinux `:z/:Z` volume labeling in the launcher (host-side concern,
harmless on non-SELinux hosts) and rootless Podman as the runtime.

### 5. Browser: none (Playwright Chromium stack removed)

On Ubuntu, `chromium` is snap-only — snaps don't work inside containers. The image
originally shipped a Playwright-managed Chromium instead, but that stack has been
removed from the Dockerfile to cut image size and build time (~170 MB browser download
plus its apt shared-library deps), together with the npm global-tools layer
(`typescript`, `typescript-language-server`, `prettier`, `tsx`, `yarn`, `pnpm`) it
depended on for `npx playwright install-deps`. The image now ships **no browser**, and
`shot-scraper` was dropped from the tool suite (§6) since it can't work without one.

Restoring a browser means reinstating the removed path — a distro chromium is not an option:
- root layer: `npx playwright install-deps chromium` (apt shared-library deps),
- user layer: `shot-scraper install` (downloads Playwright Chromium into `~/.cache/ms-playwright`),
- a stable symlink `~/.local/bin/ccbox-chromium` to the versioned binary, exposed via
  `CHROME_PATH` + a Playwright MCP config (with `--no-sandbox --disable-dev-shm-usage`),
  giving shot-scraper and the Playwright MCP one shared browser without
  revision-matching problems between independent Playwright installs.

### 6. Simon Willison tool suite (via `uv tool install`)

Installed as isolated uv tools under the `claude` user (all names/versions verified on
PyPI 2026-07-05):

| Tool | Purpose |
|---|---|
| `llm` (0.31) | CLI access to LLMs; plugins installable at runtime via `llm install ...` |
| `files-to-prompt` (0.6) | concatenate codebases for LLM context |
| `ttok` (0.3) | token counting |
| `strip-tags` (0.6) | HTML → text for piping into `llm` |
| `sqlite-utils` (3.39) | SQLite manipulation |
| `datasette` (0.65.2) | data exploration/publishing |
| `agentsview` (0.36.1) | Wes McKinney's coding-agent transcript/spend analyzer (`agentsview serve` on :8080) |

`uv tool install` (rather than `pip --break-system-packages`) keeps each tool in its own
venv — no dependency conflicts with the shared dev-tools pip layer. agentsview is
especially at home in ccbox since `~/.claude` transcripts are already mounted.

Firewall additions: `pypi.org` + `files.pythonhosted.org` (needed at runtime for
`llm install <plugin>` and `uvx`). `llm` targeting non-Anthropic providers requires
adding that provider's API domain to `firewall-domains.txt` yourself.

## Trade-off analysis

- **Ubuntu 26.04 vs 24.04:** newer toolchain vs longer field-testing. 26.04 chosen; it's LTS and this is a lab/dev image, not production.
- **Distro Node vs NodeSource:** distro Node keeps one package source and zero extra repos; NodeSource only needed if a specific Node major is required.
- **uv tools vs pip layer:** slightly larger image (one venv per tool) vs zero cross-tool dependency conflicts. Isolation wins for a long-lived image.
- **Browser in image vs none:** the Playwright Chromium was a ~170 MB download at build (the snap chromium simply cannot run in a container). Dropped — the image ships no browser; see §5 for the restoration path.

## Consequences

- Easier: apt ecosystem familiarity, Willison workflow out of the box, no Red Hat mirror dependency.
- Harder: three binaries (kubectl/helm/yq) now need periodic ARG bumps; no in-image browser (screenshots/scraping need a host-side tool or the §5 restoration path).
- Revisit: Helm 4 compatibility with existing chart workflows; whether `datasette` belongs in the image or via `uvx` on demand (image-size pressure).

## Known gaps / future work (inherited + new)

1. [ ] Checksum verification for `rustup`, `uv`, Claude Code, and yq installers (upstream ccbox gap; yq is new).
2. [ ] Multi-stage build to drop the Rust toolchain from the final image (upstream gap).
3. [x] README.md / CLAUDE.md doc pass (still say "Fedora 43", `quay.io/guimou`).
4. [x] GHCR publish workflow (GitHub Actions) for `ghcr.io/abdelhousni/ccbox-ubuntu`
   (build-and-push.yml switched to GHCR + `GITHUB_TOKEN`; package must be made public after first push).
5. [ ] arm64 support — pinned binary URLs currently assume `amd64` (fine for the NUC homelab).

## Action items

1. [x] Fork `guimou/ccbox` → `abdelhousni/ccbox-ubuntu`, push `feat/ubuntu-base`.
2. [ ] Local build + smoke test: `./ccbox --build`, then `claude --version`, `llm --version`, `agentsview --help`.
3. [ ] Verify firewall still initializes (iptables/ipset paths unchanged on Ubuntu).

---

# ADR-002: bubblewrap sandbox mode and ephemeral Claude config

**Status:** Proposed
**Date:** 2026-07-06
**Deciders:** Abdellatif (fork owner)
**Reference:** [Sandboxing AI agents on Linux](https://blog.senko.net/sandboxing-ai-agents-in-linux) (Senko Rašić)

## Context

The Podman container is a heavyweight boundary: image pull/build, its own toolchain,
per-project data plumbing. The referenced article shows a complementary model — run the
*host's* Claude Code inside a bubblewrap jail (mount + UTS namespaces): read-only system,
read-write only for `~/.claude`, `~/.cache`, and the project, and an ephemeral
`~/.claude.json` injected via file descriptor. Sandbox-as-boundary also justifies
`--dangerously-skip-permissions`, removing prompt friction.

## Decisions

### 1. New `ccbox-bwrap` launcher (host sandbox, no container)

Faithful to the article's mount model, with these adaptations:

- **`--ro-bind-try`** instead of hard `--ro-bind` for every optional path — the article's
  list hardcodes one Debian host; try-binds make the script portable across hosts.
- **Merged-usr layout**: `--ro-bind /usr` once, then `--symlink usr/bin /bin` (etc.)
  instead of binding `/bin`, `/lib*` individually (they're symlinks on modern distros).
- **No hardcoded Node path**: the article binds `/opt/node/node-v22…`; we `--ro-bind-try
  /opt /opt` and rely on `~/.local` (native Claude install bundles its runtime).
- **GitHub token parity with `ccbox`**: `gh auth token` exported as `GH_TOKEN`/`GITHUB_TOKEN`
  env vars (bwrap passes the environment through); `--no-github` opts out.
- **`--dangerously-skip-permissions` by default**, `--no-skip-permissions` to opt out —
  the article's core trade: the sandbox, not the prompt, is the boundary.
- Additions over the article: `--die-with-parent`, `--chdir "$PWD"`,
  `/etc/passwd`+`/etc/group` ro (NSS lookups), `~/.config/git` (modern git config path).

### 2. Ephemeral `~/.claude.json` in *both* modes

- bwrap mode: the article's fd trick (`exec 3<file` + `--file 3`).
- Podman mode: no fd injection available, so `ccbox` mounts a `mktemp` **copy** by
  default; `--persist-config` restores the old read-write mount. Consequence: the final
  `exec podman run` became `podman run || STATUS=$?` + cleanup + `exit $STATUS`.

## Trade-offs

- **Not adopted**: per-project `~/.claude` isolation in bwrap mode — it would duplicate
  ~100 lines of `ccbox` plumbing; bwrap mode is the "quick" mode, the container is the
  isolated one.
- **Weaker than the container**: shared network (no firewall), shared `~/.claude`
  (credentials readable), host tool versions visible. Documented in README.
- **`~/.local` is read-only** in the sandbox → `claude` cannot self-update inside it
  (matches the article; update on the host instead).

## Consequences

- Easier: instant sessions, no image lifecycle, host config immune to agent writes.
- Harder: intentional `~/.claude.json` changes now need `--persist-config` (Podman) or a
  host-side edit (bwrap).
- Revisit: seccomp/landlock layering; per-project isolation for bwrap mode if it gets real use.
