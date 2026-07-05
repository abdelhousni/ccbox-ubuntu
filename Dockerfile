# Claude Code Development Container — Ubuntu variant
# Based on Ubuntu 26.04 LTS (Resolute Raccoon)
# See TECH_CHOICES.md for the rationale behind every decision in this file.

FROM docker.io/library/ubuntu:26.04

LABEL maintainer="abdelhousni"
LABEL description="Containerized Claude Code development environment (Ubuntu base)"

# Set timezone (can be overridden at build time)
ARG TZ=UTC
ENV TZ=${TZ}

# ubuntu:26.04 is minimal: only C.UTF-8 locale is available
ENV LANG=C.UTF-8

# Build-time only: never persist into the runtime environment
ARG DEBIAN_FRONTEND=noninteractive

# Copy package list and install OS packages
COPY os-packages.txt /tmp/os-packages.txt
RUN apt-get update && apt-get upgrade -y && \
    # Filter out comments and empty lines, then install packages
    grep -v '^#' /tmp/os-packages.txt | grep -v '^$' | xargs apt-get install -y --no-install-recommends && \
    # Ubuntu names the fd binary `fdfind`
    ln -s "$(command -v fdfind)" /usr/local/bin/fd && \
    rm -rf /var/lib/apt/lists/* /tmp/os-packages.txt

# The ubuntu:26.04 image ships a default 'ubuntu' user with UID 1000 — remove it
# so we can create 'claude' with UID 1000 (required for --userns=keep-id)
RUN userdel -r ubuntu 2>/dev/null || true

# --- kubectl (latest 1.33 patch, matching the Fedora variant's kubernetes1.33-client) ---
# SHA-256 verified against the checksum published alongside the binary.
RUN cd /tmp && \
    KUBECTL_VERSION="$(curl -Ls https://dl.k8s.io/release/stable-1.33.txt)" && \
    curl -fsSLO "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" && \
    curl -fsSLO "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl.sha256" && \
    echo "$(cat kubectl.sha256)  kubectl" | sha256sum --check && \
    install -m 0755 kubectl /usr/local/bin/kubectl && \
    rm -f kubectl kubectl.sha256

# --- helm (ARG-pinned; v4.x — see TECH_CHOICES.md for the Helm 3 fallback) ---
ARG HELM_VERSION=v4.2.2
RUN cd /tmp && \
    curl -fsSLO "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" && \
    curl -fsSLO "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" && \
    sha256sum --check "helm-${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" && \
    tar -xzf "helm-${HELM_VERSION}-linux-amd64.tar.gz" && \
    install -m 0755 linux-amd64/helm /usr/local/bin/helm && \
    rm -rf linux-amd64 helm-${HELM_VERSION}-linux-amd64.tar.gz*

# --- yq (mikefarah Go yq, ARG-pinned; Ubuntu's apt `yq` is the incompatible Python wrapper) ---
ARG YQ_VERSION=v4.53.3
RUN curl -fsSL -o /usr/local/bin/yq \
        "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_amd64" && \
    chmod 0755 /usr/local/bin/yq

# Create non-root user 'claude' with UID 1000
# Using UID 1000 for compatibility with --userns=keep-id
RUN useradd -m -u 1000 -s /bin/bash claude && \
    mkdir -p /workspace \
             /home/claude/.claude/projects/-workspace \
             /home/claude/.claude/plugins \
             /home/claude/.claude/hooks \
             /home/claude/.claude/commands \
             /home/claude/.claude/skills \
             /home/claude/.claude/agents \
             /home/claude/.claude/rules \
             /home/claude/.claude/themes \
             /home/claude/.claude/statsig \
             /home/claude/.claude/todos \
             /home/claude/.claude/plans \
             /home/claude/.claude/tasks \
             /home/claude/.claude/teams \
             /home/claude/.claude/file-history \
             /home/claude/.claude/paste-cache \
             /home/claude/.claude/cache \
             /home/claude/.claude/backups \
             /home/claude/.claude/shell-snapshots \
             /home/claude/.claude/session-env \
             /home/claude/.claude/logs \
             /home/claude/.claude/debug \
             /home/claude/.config && \
    chown -R claude:claude /workspace /home/claude/.claude /home/claude/.config

# Copy firewall configuration
COPY firewall-domains.txt /etc/ccbox/firewall-domains.txt
COPY init-firewall.sh /usr/local/bin/init-firewall.sh
RUN chmod +x /usr/local/bin/init-firewall.sh

# Allow claude user to run firewall init as root without password
RUN echo "claude ALL=(root) NOPASSWD: /usr/local/bin/init-firewall.sh" >> /etc/sudoers.d/claude && \
    chmod 0440 /etc/sudoers.d/claude

# Install uv (fast Python package manager, includes uvx)
RUN curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="/usr/local/bin" sh

# Pre-install common Python dev tools (repeatedly needed across projects)
RUN pip install --break-system-packages pytest pytest-asyncio mypy httpx ruff pyright pytest-cov

# Pre-install common Node.js dev tools
# LSP servers (required by Claude Code LSP plugins), formatter, TS runner
# pnpm added here (no apt package on Ubuntu)
RUN npm install -g typescript typescript-language-server prettier tsx yarn pnpm

# Playwright Chromium shared-library dependencies (root layer; browser itself is
# installed per-user below). Ubuntu's chromium package is snap-only and unusable
# in containers — see TECH_CHOICES.md.
RUN npx -y playwright install-deps chromium && rm -rf /var/lib/apt/lists/*

# Install Claude Code using native installer
# Switch to claude user for installation
USER claude
WORKDIR /home/claude

# Install Rust toolchain
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y \
    --default-toolchain stable --profile default --component rust-analyzer
ENV PATH="/home/claude/.cargo/bin:${PATH}"
RUN cargo install cargo-watch

# Claude Code version (empty = latest, or specific version like "1.0.0")
ARG CLAUDE_VERSION=""

# Install Claude Code
RUN if [ -z "${CLAUDE_VERSION}" ]; then \
        curl -fsSL https://claude.ai/install.sh | bash; \
    else \
        curl -fsSL https://claude.ai/install.sh | bash -s -- "${CLAUDE_VERSION}"; \
    fi

# Add Claude to PATH (native installer puts it in ~/.local/bin)
# Also add npm-global/bin for host-mounted npm packages
ENV PATH="/home/claude/.npm-global/bin:/home/claude/.local/bin:${PATH}"

# --- Simon Willison tool suite (isolated venvs via uv tool) ---
# llm: CLI access to LLMs (plugins via `llm install ...` at runtime)
# files-to-prompt / ttok / strip-tags: context-prep pipeline for llm
# sqlite-utils / datasette: data manipulation and exploration
# shot-scraper: screenshots, scraping, video demos of agent work
# agentsview: coding-agent transcript & token-spend analyzer (~/.claude is mounted)
RUN uv tool install llm && \
    uv tool install files-to-prompt && \
    uv tool install ttok && \
    uv tool install strip-tags && \
    uv tool install sqlite-utils && \
    uv tool install datasette && \
    uv tool install shot-scraper && \
    uv tool install agentsview

# Install Playwright Chromium (shared by shot-scraper and Playwright MCP) and
# create a stable, version-independent symlink to the browser binary
RUN shot-scraper install && \
    CHROME_BIN="$(find /home/claude/.cache/ms-playwright -type f -name chrome -path '*chrome-linux*' | head -1)" && \
    test -n "$CHROME_BIN" && \
    ln -s "$CHROME_BIN" /home/claude/.local/bin/ccbox-chromium

# Configure git to use GH_TOKEN for HTTPS authentication when available
# This credential helper returns the token from the environment variable
RUN git config --global credential.helper '!f() { test -n "$GH_TOKEN" && echo "password=$GH_TOKEN"; }; f'

# tmux config for agent teams split-pane mode
RUN printf '%s\n' \
    'set -g mouse on' \
    'set -g exit-empty on' \
    > /home/claude/.tmux.conf

# Background monitor script for auto-closing orphaned tmux teammate panes.
# Polls every 3 seconds, kills non-lead panes where claude has exited
# (pane is running just bash) and the pane is older than 10 seconds
# (avoids race with pane startup before claude launches).
RUN cat > /home/claude/.ccbox-tmux-monitor.sh << 'MONITOR'
#!/bin/bash
while tmux has-session -t claude 2>/dev/null; do
    sleep 3
    now=$(date +%s)
    tmux list-panes -s -t claude -F '#{pane_id} #{pane_current_command} #{pane_created}' 2>/dev/null | \
    while read -r pane_id cmd created; do
        [ "$pane_id" = "%0" ] && continue
        if [ "$cmd" = "bash" ]; then
            age=$((now - created))
            [ "$age" -gt 10 ] && tmux kill-pane -t "$pane_id" 2>/dev/null
        fi
    done
done
MONITOR
RUN chmod +x /home/claude/.ccbox-tmux-monitor.sh

# Container-friendly Chrome flags (rootless container, limited /dev/shm)
# ccbox-chromium is the stable symlink to the Playwright-managed Chromium
ENV CHROME_PATH="/home/claude/.local/bin/ccbox-chromium"
ENV CHROME_FLAGS="--no-sandbox --disable-dev-shm-usage"

# Playwright MCP config file: point at the shared Playwright Chromium
# (works around known --executable-path CLI bugs in some @playwright/mcp versions)
RUN cat > /home/claude/.playwright-mcp-config.json << 'PWCONFIG'
{
  "browser": {
    "browserName": "chromium",
    "launchOptions": {
      "executablePath": "/home/claude/.local/bin/ccbox-chromium",
      "args": ["--no-sandbox", "--disable-dev-shm-usage"]
    }
  }
}
PWCONFIG

# Set working directory to workspace
WORKDIR /workspace

# Default command - start bash shell
CMD ["/bin/bash"]
