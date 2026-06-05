#!/usr/bin/env bash
# setup.sh — full VM provisioning for sing-box VLESS+Reality proxy
#
# Idempotent: safe to re-run.  Run as a user with sudo privileges.
# Usage: sudo bash scripts/setup.sh
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL_DIR="/opt/sing-box-proxy"
SYSTEMD_UNIT="/etc/systemd/system/sing-box-proxy.service"
NGINX_STREAM_DIR="/etc/nginx/stream.d"
NGINX_STREAM_CONF="$NGINX_STREAM_DIR/proxy-routing.conf"

# ── helpers ────────────────────────────────────────────────────────────────
bold()  { printf '\033[1m%s\033[0m\n' "$*"; }
green() { printf '\033[32m✔  %s\033[0m\n' "$*"; }
warn()  { printf '\033[33m⚠  %s\033[0m\n' "$*"; }
die()   { printf '\033[31m✘  %s\033[0m\n' "$*" >&2; exit 1; }
step()  { printf '\n\033[1;34m──► %s\033[0m\n' "$*"; }

require_root() {
    [[ $EUID -eq 0 ]] || die "Please run as root: sudo bash scripts/setup.sh"
}

# ── 1. prerequisites ───────────────────────────────────────────────────────
step "Checking prerequisites"
require_root

# Docker
if ! command -v docker &>/dev/null; then
    bold "Installing Docker..."
    curl -fsSL https://get.docker.com | sh
    systemctl enable --now docker
    green "Docker installed"
else
    green "Docker present: $(docker --version)"
fi

# docker compose (v2 plugin)
if ! docker compose version &>/dev/null; then
    die "Docker Compose v2 plugin not found.  Install via: apt install docker-compose-plugin"
fi
green "Docker Compose present: $(docker compose version --short)"

# Nginx with stream module
if ! command -v nginx &>/dev/null; then
    apt-get update -qq
    apt-get install -y nginx-full
    green "Nginx installed"
else
    # Verify stream module is compiled in
    if ! nginx -V 2>&1 | grep -q 'with-stream'; then
        warn "Nginx stream module not detected.  Reinstalling nginx-full..."
        apt-get install -y --reinstall nginx-full
    fi
    green "Nginx present: $(nginx -v 2>&1)"
fi

# openssl (for short_id generation)
command -v openssl &>/dev/null || apt-get install -y openssl

# ── 2. deploy files ────────────────────────────────────────────────────────
step "Deploying repository to $INSTALL_DIR"

if [[ "$REPO_DIR" != "$INSTALL_DIR" ]]; then
    mkdir -p "$INSTALL_DIR"
    cp -r "$REPO_DIR"/. "$INSTALL_DIR/"
    green "Files copied to $INSTALL_DIR"
else
    green "Already running from $INSTALL_DIR"
fi

cd "$INSTALL_DIR"

# ── 3. generate keys ───────────────────────────────────────────────────────
step "Generating Reality keys"

if [[ ! -f "$INSTALL_DIR/sing-box/config.json" ]]; then
    bash "$INSTALL_DIR/scripts/generate-keys.sh" --update
    green "Keys generated and config.json created"
else
    warn "sing-box/config.json already exists — skipping key generation"
    warn "Delete it and re-run if you need fresh keys"
fi

# ── 4. configure nginx stream ──────────────────────────────────────────────
step "Configuring Nginx stream module"

mkdir -p "$NGINX_STREAM_DIR"

if [[ ! -f "$NGINX_STREAM_CONF" ]]; then
    cp "$INSTALL_DIR/nginx/stream.d/proxy-routing.conf" "$NGINX_STREAM_CONF"
    green "Stream routing config installed at $NGINX_STREAM_CONF"
else
    warn "$NGINX_STREAM_CONF already exists — diff it against nginx/stream.d/proxy-routing.conf manually"
fi

# Patch nginx.conf to include the stream block if not already present
NGINX_CONF="/etc/nginx/nginx.conf"
if ! grep -q 'stream.d' "$NGINX_CONF"; then
    # Append stream block before the last closing brace
    cat >> "$NGINX_CONF" << 'EOF'

stream {
    log_format proxy '$remote_addr [$time_local] $protocol '
                     '$status $bytes_sent $bytes_received '
                     '$session_time -> $upstream_addr';
    access_log /var/log/nginx/stream_access.log proxy;
    include /etc/nginx/stream.d/*.conf;
}
EOF
    green "Stream block appended to $NGINX_CONF"
else
    warn "Stream block already present in $NGINX_CONF"
fi

# ── 5. remind about cloud-drive config migration ───────────────────────────
step "Cloud-drive config migration check"

EXISTING_443=$(grep -rl 'listen 443' /etc/nginx/sites-enabled/ 2>/dev/null || true)
if [[ -n "$EXISTING_443" ]]; then
    warn "The following site configs still listen on :443 and MUST be migrated to :4430:"
    echo "$EXISTING_443" | sed 's/^/    /'
    warn "See nginx/sites-available/cloud-drive.conf.example for guidance."
    warn "IMPORTANT: complete this step before reloading Nginx."
else
    green "No :443 conflicts detected in sites-enabled"
fi

# ── 6. test nginx config ───────────────────────────────────────────────────
step "Testing Nginx configuration"
if nginx -t 2>&1; then
    systemctl reload nginx
    green "Nginx reloaded"
else
    die "Nginx config test failed.  Fix errors above before continuing."
fi

# ── 7. UFW firewall ────────────────────────────────────────────────────────
step "Configuring UFW firewall"

if command -v ufw &>/dev/null; then
    ufw --force enable
    ufw allow 22/tcp    comment 'SSH'
    ufw allow 80/tcp    comment 'HTTP (ACME + redirects)'
    ufw allow 443/tcp   comment 'HTTPS (Nginx stream: cloud drive + Reality proxy)'
    ufw status verbose
    green "UFW rules applied"
else
    warn "UFW not installed — configure firewall manually (see README)"
fi

# ── 8. install systemd unit ────────────────────────────────────────────────
step "Installing systemd unit"

# Patch WorkingDirectory in the unit file to point to the install dir
sed "s|/opt/sing-box-proxy|$INSTALL_DIR|g" \
    "$INSTALL_DIR/systemd/sing-box-proxy.service" > "$SYSTEMD_UNIT"

systemctl daemon-reload
systemctl enable sing-box-proxy.service
systemctl start  sing-box-proxy.service
green "sing-box-proxy.service enabled and started"

# ── 9. verify ─────────────────────────────────────────────────────────────
step "Verification"

sleep 3
if ss -tlnp | grep -q ':8443'; then
    green "sing-box is listening on 127.0.0.1:8443"
else
    warn "Port 8443 not yet open — check: docker compose logs"
fi

bold ""
bold "=== Setup complete ==="
echo ""
echo "Next steps:"
echo "  1. Add DNS A record:  proxy.cloudphotos.top → 172.188.17.176"
echo "  2. Copy public key and configure Clash Meta (see clash/config.example.yaml)"
echo "  3. Test connectivity:  curl -v https://proxy.cloudphotos.top"
echo ""
