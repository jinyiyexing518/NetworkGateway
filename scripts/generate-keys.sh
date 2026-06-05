#!/usr/bin/env bash
# generate-keys.sh — Reality keypair + UUID + short_id generator
#
# Requires: Docker (to run sing-box), openssl
# Usage:    bash scripts/generate-keys.sh
#           bash scripts/generate-keys.sh --update   # auto-patch config.json
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
CONFIG_FILE="$REPO_ROOT/sing-box/config.json"
SING_BOX_IMAGE="${SING_BOX_IMAGE:-ghcr.io/sagernet/sing-box:latest}"

# ── helpers ────────────────────────────────────────────────────────────────
bold()  { printf '\033[1m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }
red()   { printf '\033[31m%s\033[0m\n' "$*" >&2; }

check_docker() {
    if ! command -v docker &>/dev/null; then
        red "ERROR: Docker is not installed or not in PATH."
        exit 1
    fi
    if ! docker info &>/dev/null; then
        red "ERROR: Docker daemon is not running (or permission denied)."
        red "       Try: sudo usermod -aG docker \$USER && newgrp docker"
        exit 1
    fi
}

# ── main ───────────────────────────────────────────────────────────────────
check_docker

bold "=== sing-box Reality Key Generator ==="
echo ""
echo "Pulling image (if not cached): $SING_BOX_IMAGE"
docker pull --quiet "$SING_BOX_IMAGE"

# Reality Ed25519 keypair
echo ""
echo "Generating Reality keypair..."
KEYPAIR=$(docker run --rm "$SING_BOX_IMAGE" generate reality-keypair)
PRIVATE_KEY=$(echo "$KEYPAIR" | awk '/PrivateKey/ {print $2}')
PUBLIC_KEY=$(echo  "$KEYPAIR" | awk '/PublicKey/  {print $2}')

# UUID
echo "Generating UUID..."
UUID=$(docker run --rm "$SING_BOX_IMAGE" generate uuid)

# Short ID (4 bytes = 8 hex chars; increase to up to 8 bytes / 16 hex for stronger id)
SHORT_ID=$(openssl rand -hex 4)

# ── output ─────────────────────────────────────────────────────────────────
echo ""
bold "=== SERVER — paste into sing-box/config.json ==="
echo "  UUID:        $UUID"
echo "  PrivateKey:  $PRIVATE_KEY"
echo "  ShortID:     $SHORT_ID"
echo ""
bold "=== CLIENT — paste into clash/config.yaml ==="
echo "  UUID:        $UUID"
echo "  PublicKey:   $PUBLIC_KEY"
echo "  ShortID:     $SHORT_ID"

# ── optional auto-patch ────────────────────────────────────────────────────
if [[ "${1:-}" == "--update" ]]; then
    if [[ ! -f "$CONFIG_FILE" ]]; then
        cp "$REPO_ROOT/sing-box/config.json.example" "$CONFIG_FILE"
        echo ""
        echo "Created $CONFIG_FILE from example."
    fi

    # Use sed to replace placeholder strings
    sed -i \
        -e "s|REPLACE_WITH_YOUR_UUID|$UUID|g" \
        -e "s|REPLACE_WITH_PRIVATE_KEY|$PRIVATE_KEY|g" \
        -e "s|REPLACE_WITH_SHORT_ID|$SHORT_ID|g" \
        "$CONFIG_FILE"

    # Ensure the config is not world-writable; world-readable is needed for
    # the container's nobody user (UID 65534) to read the bind-mounted file.
    chmod 644 "$CONFIG_FILE"

    green ""
    green "config.json updated.  Public key for Clash Meta: $PUBLIC_KEY"
    green "Run: docker compose up -d"
else
    echo ""
    echo "Tip: run with --update to automatically patch sing-box/config.json"
    echo "     bash scripts/generate-keys.sh --update"
fi
