# Contributing to ccbox

## Local Development

### Building the image

```bash
# Build locally (creates ccbox:latest)
./ccbox --build

# Build a specific version
./ccbox --build --claude-version <version>

# Use locally-built image instead of pulling from registry
./ccbox --local
```

### Adding OS packages

Edit `os-packages.txt` (one package per line) and rebuild:

```bash
echo "package-name" >> os-packages.txt
./ccbox --build
```

### Adding firewall domains

Edit `firewall-domains.txt` and rebuild:

```bash
echo "example.com" >> firewall-domains.txt
./ccbox --build
```

## File Structure

| File | Description |
|------|-------------|
| `ccbox` | Host launch script (Podman container) |
| `ccbox-bwrap` | Host launch script (bubblewrap sandbox, no container) |
| `Dockerfile` | Container image definition (Ubuntu 26.04 base) |
| `CLAUDE_VERSION` | Claude Code version for builds |
| `os-packages.txt` | apt packages to install |
| `firewall-domains.txt` | Allowed domains when firewall is enabled |
| `init-firewall.sh` | Firewall initialization script (iptables/ipset) |
| `CLAUDE.md` | Claude Code project instructions |

## CI/CD

The container image is automatically built and pushed to `ghcr.io/abdelhousni/ccbox-ubuntu` when changes are pushed to the `main` branch.

### Automatic Build Triggers

The workflow triggers on changes to:

- `CLAUDE_VERSION` - Claude Code version file
- `Dockerfile` - Container definition
- `os-packages.txt` - OS package list
- `firewall-domains.txt` - Firewall allowed domains
- `init-firewall.sh` - Firewall script
- `ccbox` - Host launch script

### Image Tags

| Tag | Description |
|-----|-------------|
| `latest` | Most recent build |
| `X.Y.Z` | Specific Claude Code version |
| `abc1234` | Git commit SHA (short) |

### Pulling Pre-built Images

```bash
# Pull the latest image
podman pull ghcr.io/abdelhousni/ccbox-ubuntu:latest

# Pull a specific version
podman pull ghcr.io/abdelhousni/ccbox-ubuntu:<version>
```

### Manual Workflow Dispatch

You can manually trigger a build from the GitHub Actions UI with an optional version override.

### GitHub Container Registry (GHCR)

No registry credentials need to be configured. The workflow authenticates with the
built-in `GITHUB_TOKEN` (granted `packages: write`), and the `org.opencontainers.image.source`
label in the Dockerfile links the package to this repository.

One-time setup after the first push: the package is created **private** by default.
Make it public (Package settings → Change visibility) so `./ccbox` can pull it
without authentication.

### Updating Claude Code Version

To release a new version:

```bash
# Update the version file
echo "2.1.37" > CLAUDE_VERSION

# Commit and push
git add CLAUDE_VERSION
git commit -m "chore: bump Claude Code version to 2.1.37"
git push origin main
```
