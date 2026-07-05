# Claude Code Development Container — Ubuntu variant
# Based on Ubuntu 26.04 LTS (Resolute Raccoon)
# See TECH_CHOICES.md for the rationale behind every decision in this file.

FROM docker.io/library/ubuntu:26.04

LABEL maintainer="abdelhousni"
LABEL description="Containerized Claude Code development environment (Ubuntu base)"
LABEL org.opencontainers.image.source="https://github.com/abdelhousni/ccbox-ubuntu"

ARG TZ=UTC
ENV TZ=${TZ} \
    LANG=C.UTF-8 \
    DEBIAN_FRONTEND=noninteractive

# ── OS packages ─────────────────────────────────────────────────────────────
COPY os-packages.txt /tmp/os-packages.txt
RUN apt-get update && apt-get upgrade -y && \
    grep -vE '^(#|$)' /tmp/os-packages.txt | \
      xargs apt-get install -y --no-install-recommends && \
    ln -s "$(command -v fdfind)" /usr/local/bin/fd && \
    rm -rf /var/lib/apt/lists/* /tmp/os-packages.txt

# ── Drop default 'ubuntu' user, create 'claude' (UID 1000) ──────────────────
RUN userdel -r ubuntu 2>/dev/null || true && \
    useradd -m -u 1000 -s /bin/bash claude && \
    mkdir -p /workspace \
        /home/claude/.config \
        /home/claude/.claude/{projects/-workspace,plugins,hooks,commands,skills,\
agents,rules,themes,statsig,todos,plans,tasks,teams,file-history,\
paste-cache,cache,backups,shell-snapshots,session-env,logs,debug} && \
    chown -R claude:claude /workspace /home/claude/.claude /home/claude/.config

# ── kubectl ──────────────────────────────────────────────────────────────────
RUN set -ex; cd /tmp && \
    KUBECTL_VERSION="$(curl -Ls https://dl.k8s.io/release/stable-1.33.txt)" && \
    curl -fsSLO "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" && \
    curl -fsSLO "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl.sha256" && \
    echo "$(cat kubectl.sha256)  kubectl" | sha256sum --check && \
    install -m 0755 kubectl /usr/local/bin/kubectl && \
    rm -f kubectl kubectl.sha256

# ── helm ─────────────────────────────────────────────────────────────────────
ARG HELM_VERSION=v4.2.2
RUN set -ex; cd /tmp && \
    curl -fsSLO "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" && \
    curl -fsSLO "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" && \
    sha256sum --check "helm-${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" && \
    tar -xzf "helm-${HELM_VERSION}-linux-amd64.tar.gz" linux-amd64/helm && \
    install -m 0755 linux-amd64/helm /usr/local/bin/helm && \
    rm -rf linux-amd64 "helm-${HELM_VERSION}-linux-amd64.tar.gz"*

# ── yq ───────────────────────────────────────────────────────────────────────
ARG YQ_VERSION=v4.53.3
RUN curl -fsSL -o /usr/local/bin/yq \
        "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_amd64" && \
    chmod 0755 /usr/local/bin/yq

# ── Firewall helper ──────────────────────────────────────────────────────────
COPY firewall-domains.txt /etc/ccbox/firewall-domains.txt
COPY init-firewall.sh /usr/local/bin/init-firewall.sh
RUN chmod +x /usr/local/bin/init-firewall.sh && \
    echo "claude ALL=(root) NOPASSWD: /usr/local/bin/init-firewall.sh" \
      > /etc/sudoers.d/claude && \
    chmod 0440 /etc/sudoers.d/claude

# ── uv + Python tools ────────────────────────────────────────────────────────
RUN curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="/usr/local/bin" sh && \
    pip install --break-system-packages --no-cache-dir \
        pytest pytest-asyncio mypy httpx ruff pyright pytest-cov

# ── Node.js global tools + Playwright deps ───────────────────────────────────
RUN npm install -g --no-fund --no-audit \
        typescript typescript-language-server prettier tsx yarn pnpm && \
    npx -y playwright install-deps chromium && \
    rm -rf /var/lib/apt/lists/* ~/.npm

# ════════════════════════════════════════════════════════════════════════════
# User-space layer (everything below runs as 'claude')
# ════════════════════════════════════════════════════════════════════════════
USER claude
WORKDIR /home/claude

# ── Rust toolchain ───────────────────────────────────────────────────────────
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | \
        sh -s -- -y --default-toolchain stable --profile default \
                    --component rust-analyzer && \
    ~/.cargo/bin/cargo install cargo-watch
ENV PATH="/home/claude/.cargo/bin:${PATH}"

# ── Claude Code ──────────────────────────────────────────────────────────────
ARG CLAUDE_VERSION=""
RUN INSTALL_CMD="curl -fsSL https://claude.ai/install.sh | bash" && \
    if [ -n "${CLAUDE_VERSION}" ]; then \
        eval "$INSTALL_CMD -s -- ${CLAUDE_VERSION}"; \
    else \
        eval "$INSTALL_CMD"; \
    fi
ENV PATH="/home/claude/.npm-global/bin:/home/claude/.local/bin:${PATH}"

# ── Simon Willison tool suite ────────────────────────────────────────────────
RUN uv tool install llm && \
    uv tool install files-to-prompt && \
    uv tool install ttok && \
    uv tool install strip-tags && \
    uv tool install sqlite-utils && \
    uv tool install datasette && \
    uv tool install shot-scraper && \
    uv tool install agentsview

# ── Playwright Chromium (user-space) ─────────────────────────────────────────
RUN shot-scraper install && \
    CHROME_BIN="$(find /home/claude/.cache/ms-playwright -type f \
        -name chrome -path '*chrome-linux*' | head -1)" && \
    test -n "$CHROME_BIN" && \
    ln -s "$CHROME_BIN" /home/claude/.local/bin/ccbox-chromium

ENV CHROME_PATH="/home/claude/.local/bin/ccbox-chromium"
ENV CHROME_FLAGS="--no-sandbox --disable-dev-shm-usage"

# ── git credential helper ────────────────────────────────────────────────────
RUN git config --global credential.helper \
    '!f() { test -n "$GH_TOKEN" && echo "password=$GH_TOKEN"; }; f'

# ── tmux config ───────────────────────────────────────────────────────────────
RUN printf 'set -g mouse on\nset -g exit-empty on\n' > /home/claude/.tmux.conf

# ── tmux orphan-pane monitor ──────────────────────────────────────────────────
COPY --chown=claude:claude ccbox-tmux-monitor.sh /home/claude/.ccbox-tmux-monitor.sh
RUN chmod +x /home/claude/.ccbox-tmux-monitor.sh

# ── Playwright MCP config ────────────────────────────────────────────────────
RUN printf '{\n  "browser": {\n    "browserName": "chromium",\n    "launchOptions": {\n      "executablePath": "/home/claude/.local/bin/ccbox-chromium",\n      "args": ["--no-sandbox", "--disable-dev-shm-usage"]\n    }\n  }\n}\n' \
    > /home/claude/.playwright-mcp-config.json

WORKDIR /workspace
CMD ["/bin/bash"]
