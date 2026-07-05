# ccbox-ubuntu

An opinionated, containerized Claude Code environment — Ubuntu variant.

[![Release](https://github.com/abdelhousni/ccbox-ubuntu/actions/workflows/release.yml/badge.svg)](https://github.com/abdelhousni/ccbox-ubuntu/actions/workflows/release.yml)

## What is ccbox?

ccbox is a way to run [Claude Code](https://claude.com/product/claude-code) inside a container. This is a fork of [guimou/ccbox](https://github.com/guimou/ccbox) (Fedora 43 base) rebased on Ubuntu 26.04 LTS — see [TECH_CHOICES.md](TECH_CHOICES.md) for the full rationale. It provides:

- **Isolation** - Each project gets its own history, todos, and session data
- **Multi-session** - Run multiple Claude Code sessions simultaneously in the same project
- **Consistency** - Same Ubuntu-based environment everywhere, with common dev tools pre-installed
- **Rootless Podman** - Runs without root privileges using user namespaces
- **SELinux support** - Proper volume labeling on SELinux hosts (Fedora, RHEL); harmless elsewhere

## Installation

### Prerequisites

- [Podman](https://podman.io/docs/installation) installed and configured for rootless operation
- Linux or macOS with [Podman Desktop](https://podman-desktop.io/downloads)

### Option 1: Clone the repository

```bash
git clone https://github.com/abdelhousni/ccbox-ubuntu.git
cp ccbox-ubuntu/ccbox ~/.local/bin/
```

### Option 2: Download the script directly

```bash
curl -fsSL https://raw.githubusercontent.com/abdelhousni/ccbox-ubuntu/main/ccbox -o ~/.local/bin/ccbox
chmod +x ~/.local/bin/ccbox
```

Make sure `~/.local/bin` is in your PATH.

### Installation Help

Run `ccbox --install` to get OS and shell-specific installation instructions:

```bash
./ccbox --install  # Shows symlink-based installation instructions
```

## Usage

```bash
# Run Claude Code in the current directory
ccbox

# Use a specific Claude Code version (if a container build exists for this version)
ccbox --claude-version <version>

# Pass arguments directly to Claude Code
ccbox -- --help
ccbox -- --version

# Run with network firewall (restricts outbound connections, Linux only)
ccbox --with-firewall

# Disable GitHub token injection
ccbox --no-github

# Build a local image (for development or Apple Silicon)
ccbox --build

# Use locally-built image
ccbox --local

# Disable clipboard access (for extra security)
ccbox --no-clipboard

# List active sessions for the current project
ccbox --list-sessions
```

You can run multiple sessions simultaneously in the same project directory. Each session gets a unique container, while sharing project data (history, todos, plans, tasks).

The container image is automatically pulled from `ghcr.io/abdelhousni/ccbox-ubuntu` on first run.

### Bubblewrap mode (no container)

`ccbox-bwrap` runs Claude Code **directly on the host** inside a [bubblewrap](https://github.com/containers/bubblewrap) sandbox — a lightweight alternative to the Podman container, adapted from [Senko Rašić's sandboxing write-up](https://blog.senko.net/sandboxing-ai-agents-in-linux). No image to pull or build, instant startup, and the host toolchain is used as-is (requires `claude` installed on the host).

```bash
sudo apt install bubblewrap            # one-time host dependency
./ccbox-bwrap                          # sandbox claude in the current directory
./ccbox-bwrap --no-skip-permissions    # keep Claude's permission prompts
./ccbox-bwrap -- --version             # pass args through to claude
```

The sandbox gets read-only system directories, read-write access to only `~/.claude`, `~/.cache`, and the current project directory, and an **ephemeral** `~/.claude.json` (injected via file descriptor — in-sandbox writes never reach the host file). Because the sandbox is the safety boundary, claude runs with `--dangerously-skip-permissions` by default.

Compared to the container: no per-project data isolation, no network firewall, and the agent sees your host tool versions. Use `./ccbox` (optionally `--with-firewall`) when you want stronger separation.

## What's Included

The container includes common development tools that Claude Code can use directly or through skills and hooks.

| Category | Tools |
|----------|-------|
| **Editors & Terminal** | vim, nano, tmux |
| **Search** | ripgrep (`rg`), fd-find (`fd`), tree |
| **Languages** | Node.js (npm, pnpm, yarn), Python 3 (pip, venv, `uv`/`uvx`), Rust (rustup, cargo, rust-analyzer, cargo-watch) |
| **Build** | make, cmake, gcc, g++, pkg-config |
| **Version Control** | git, gh (GitHub CLI) |
| **Code Quality** | ruff, mypy, pyright, ShellCheck, prettier |
| **Database Clients** | sqlite3, psql, mysql, redis-cli |
| **DevOps** | kubectl, helm, ansible |
| **Networking** | curl, openssh-client, dnsutils (dig, nslookup) |
| **LLM / agentic CLI** | [Simon Willison's suite](https://llm.datasette.io/): `llm`, `files-to-prompt`, `ttok`, `strip-tags`, `sqlite-utils`, `datasette`, `shot-scraper`, `agentsview` |
| **Browser** | Playwright-managed Chromium (shared by `shot-scraper` and the Playwright MCP; Ubuntu's chromium is snap-only and can't run in containers) |
| **Other** | graphviz, jq, yq (Go version), xclip, wl-clipboard |

To add packages, clone the repo, edit `os-packages.txt`, and build locally:

```bash
echo "your-package" >> os-packages.txt
./ccbox --build
./ccbox --local
```

## Configuration

### Ephemeral ~/.claude.json

By default both launchers give the agent a **throwaway copy** of `~/.claude.json`, so a session can never permanently modify your host Claude config. If you want in-session changes (onboarding state, MCP servers, project trust) to persist, opt out in container mode:

```bash
ccbox --persist-config
```

(`ccbox-bwrap` is always ephemeral — edit `~/.claude.json` on the host directly.)

### Vertex AI

To use Claude via Google Cloud Vertex AI:

```bash
export CLAUDE_CODE_USE_VERTEX=1
export ANTHROPIC_VERTEX_PROJECT_ID="your-project-id"
ccbox
```

Your gcloud credentials (`~/.config/gcloud`) are mounted read-only.

### Pin a version (for teams)

Create a `CLAUDE_VERSION` file in the ccbox directory:

```bash
echo "<version>" > ~/path/to/ccbox/CLAUDE_VERSION
```

This ensures everyone uses the same version. The `--claude-version` flag overrides this file.

### GitHub Authentication

For Claude Code to interact with GitHub (clone private repos, push, create PRs), authenticate on the host **before** launching ccbox:

```bash
# One-time setup on host
gh auth login
```

Follow the prompts to authenticate via browser or token. The OAuth token is automatically detected and injected into the container as `GH_TOKEN`.

**How it works:**
- Token is auto-detected from host's `gh` CLI
- Git HTTPS operations work automatically inside the container
- `gh` CLI commands work inside the container
- No sensitive files are mounted (no `~/.ssh`, no `~/.config/gh`)

**CLI options:**

```bash
ccbox                              # Auto-detect and inject token (default)
ccbox --no-github                  # Launch without GitHub token
ccbox --with-github                # Explicitly request token (warn if unavailable)
ccbox --github-token "ghp_xxx"     # Use specific token instead of auto-detecting
```

**Security notes:**
- The token is a revocable OAuth token, not your SSH key
- Revoke anytime: GitHub Settings → Developer settings → Personal access tokens
- For extra security, use `--with-firewall` to limit network access
- Use fine-grained PATs for minimal scope

## Architecture

```mermaid
flowchart TB
    subgraph Host["Host Machine"]
        CWD["Current Directory"]
        GlobalConfig["~/.claude/"]
        ProjectData["~/.claude/ccbox-projects/"]
        GCloud["~/.config/gcloud/"]
    end

    subgraph Container["ccbox Container"]
        Workspace["/workspace"]
        ClaudeHome["/home/claude/.claude/"]
        ClaudeCode["Claude Code"]
    end

    subgraph GlobalMounts["Global Mounts (shared)"]
        direction LR
        Settings["settings.json<br/>settings.local.json<br/>keybindings.json"]
        Auth[".credentials.json"]
        Extensions["hooks/ commands/<br/>skills/ agents/"]
        Memory["CLAUDE.md<br/>rules/"]
        Cache["statsig/"]
    end

    CWD -->|"mount (rw)"| Workspace
    GlobalConfig --> GlobalMounts
    GlobalMounts --> ClaudeHome
    ProjectData -->|"history, todos,<br/>plans, tasks,<br/>plugins (per-project)"| ClaudeHome
    GCloud -->|"mount (ro)"| Container

    ClaudeCode --> Workspace
```

## Where Data Lives

| Location | Purpose | Scope |
|----------|---------|-------|
| **Settings** | | |
| `~/.claude/settings.json` | Global settings | Shared |
| `~/.claude/settings.local.json` | Local settings (not synced) | Shared |
| `~/.claude/keybindings.json` | Keyboard shortcuts | Shared |
| **Authentication** | | |
| `~/.claude/.credentials.json` | API credentials | Shared |
| `~/.claude.json` | Claude config | Shared |
| **Extensions** | | |
| `~/.claude/hooks/` | Custom hooks | Shared |
| `~/.claude/commands/` | Global slash commands | Shared |
| `~/.claude/skills/` | Global skills | Shared |
| `~/.claude/agents/` | Global subagents | Shared |
| **Memory & Rules** | | |
| `~/.claude/CLAUDE.md` | Global memory/instructions | Shared |
| `~/.claude/rules/` | Global rules | Shared |
| **Project Data** | | |
| `~/.claude/ccbox-projects/{name}_{hash}/` | History, todos, plans, tasks, plugins | Per-project |

Each project directory gets isolated session data based on a hash of the workspace path, so you can have multiple projects with the same name in different locations. Multiple concurrent sessions in the same project share this data.

## Platform Notes

### Linux (x86_64)

The container image is pulled from `ghcr.io/abdelhousni/ccbox-ubuntu`. This is the primary supported platform with full feature support including:
- SELinux volume labeling
- Firewall restrictions (`--with-firewall`)
- Clipboard access via Wayland or X11
- PulseAudio for audio support

### macOS (Apple Silicon)

On macOS, you should build a local ARM64 image to avoid x86 emulation:

```bash
ccbox --build          # Build native ARM64 image
ccbox                  # Auto-detects and uses local image
```

**Differences from Linux:**
- Firewall feature is not supported (requires Linux iptables)
- Clipboard access requires XQuartz for X11 support
- SELinux labels are automatically omitted (not needed with virtiofs)
- Podman machine must be running (`podman machine start`)

**Memory requirements:** Allocate at least 6GB RAM to the Podman VM for comfortable operation.

## Clipboard Support

Image pasting (CTRL+V) requires display server access:

- **Linux/Wayland**: Automatically detected via `$WAYLAND_DISPLAY`
- **Linux/X11**: Automatically detected via `$DISPLAY` and `/tmp/.X11-unix`
- **macOS**: Requires [XQuartz](https://www.xquartz.org/) with "Allow connections from network clients" enabled

To disable clipboard access: `ccbox --no-clipboard`

**Note:** Clipboard image pasting in containers has known limitations. If CTRL+V doesn't work, use file paths instead (e.g., paste `/path/to/image.png`).

## Firewall

<details>
<summary>Network restriction details (Linux only)</summary>

When launched with `--with-firewall`, outbound connections are restricted to:

- Anthropic APIs (`api.anthropic.com`, `statsig.anthropic.com`)
- GitHub (`github.com`, `api.github.com`, plus their IP ranges)
- npm registry (`registry.npmjs.org`)
- PyPI (`pypi.org`, `files.pythonhosted.org`) — needed for `llm install <plugin>` and `uvx` at runtime
- Sentry (`sentry.io`)

The firewall uses iptables/ipset and requires `NET_ADMIN` and `NET_RAW` capabilities (added automatically).

To add allowed domains, clone the repo and edit `firewall-domains.txt`, then use `--local` mode:

```bash
echo "example.com" >> firewall-domains.txt
./ccbox --build
./ccbox --local --with-firewall
```

</details>

## Development

### Building Locally

```bash
# Build with latest Claude Code version
ccbox --build

# Build with specific version
ccbox --build --claude-version <version>

# Use the local image
ccbox --local
```

### Debug Mode

Set `DEBUG=1` to print the full podman command before execution:

```bash
DEBUG=1 ccbox
```

### Memory Requirements

- **Linux**: 4GB RAM minimum
- **macOS Podman VM**: 6GB RAM recommended (configure in Podman Desktop settings)

See [CONTRIBUTING.md](CONTRIBUTING.md) for:

- Adding OS packages
- CI/CD setup and GitHub Container Registry (GHCR) configuration

## License

[Apache License 2.0](LICENSE.md)
