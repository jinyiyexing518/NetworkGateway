# NetworkGateway — VLESS + Reality Proxy on Azure VM

Personal secure proxy service running alongside an existing Nginx + CloudPhoto on the same Azure Ubuntu VM.

---

## Deployed Configuration

| Item | Value |
|---|---|
| VM IP | `172.188.17.176` |
| SSH User | `zhangchi` |
| Cloud drive domain | `cloudphotos.top` |
| Proxy entry subdomain | `proxy.cloudphotos.top` |
| Cloud drive internal port | `:4430` (moved from :443) |
| sing-box internal port | `:8443` (localhost only) |
| Reality steal domain | `www.microsoft.com` |
| UUID | `cb05dd25-3e20-427a-a8ed-2500fb0bbf60` |
| Public Key (client) | `gl34NJ6lERc4C9rBdySq9_av-q2jeI-A7vov93Tmkk8` |
| Short ID | `4c6ac400` |

> PrivateKey lives only in `/opt/sing-box-proxy/sing-box/config.json` on the VM — never committed to git.

---

## Architecture

```
Mobile Device (Clash Meta)
        │
        │ TCP :443  (SNI = www.microsoft.com — Reality steal domain)
        ▼
Azure VM Public IP
        │
        ▼
Nginx stream module  (ssl_preread — no TLS termination)
   ├── SNI: cloudphotos.top  ──────────────►  Nginx HTTPS :4430  →  Cloud Drive
   └── SNI: <anything else>  ─────────►  sing-box     :8443  →  Internet
                                            (Docker, localhost only)
```

Key points:
- Port **443** is the sole external entry point for both services.
- sing-box is **not** exposed directly to the internet (bound to `127.0.0.1:8443`).
- Reality protocol: the server fingerprints as `www.microsoft.com`; unauthorised traffic is silently forwarded to that site.
- No new TLS certificate is needed for the proxy subdomain.

---

## Repository Structure

```
NetworkGateway/
├── README.md
├── docker-compose.yml                     # sing-box container
├── .env.example                           # version pin template
├── .gitignore
├── sing-box/
│   └── config.json.example               # copy → config.json, fill in keys
├── nginx/
│   ├── stream.d/
│   │   └── proxy-routing.conf            # SNI routing on :443
│   ├── sites-available/
│   │   └── cloud-drive.conf.example      # migrate cloud drive :443 → :4430
│   └── nginx.conf.snippet                # stream {} block to add to nginx.conf
├── scripts/
│   ├── generate-keys.sh                  # Reality keypair + UUID generator
│   └── setup.sh                          # full VM provisioning (run as root)
├── systemd/
│   └── sing-box-proxy.service            # auto-start on boot
└── clash/
    └── config.example.yaml               # Clash Meta / mihomo client config
```

---

## Prerequisites

| Requirement | Notes |
|---|---|
| Ubuntu 22.04 LTS | Tested on this version |
| Docker Engine | Installed via `curl -fsSL https://get.docker.com \| sudo sh` |
| Docker Compose v2 | Included with Docker Engine (`docker compose` plugin) |
| `nginx-full` | **Must be `nginx-full`**, not `nginx` — stream module required |
| `openssl` | Pre-installed on Ubuntu |

---

## Step 1 — DNS Setup

Add an **A record** for `proxy.cloudphotos.top` at your DNS registrar:

```
proxy.cloudphotos.top.  300  IN  A  172.188.17.176
```

> `proxy.cloudphotos.top` is only used by the client to resolve the VM's IP.
> The actual TLS SNI in the handshake is `www.microsoft.com` (Reality steal domain),
> so **no TLS certificate is required** for this subdomain.

Verify propagation:
```bash
dig +short proxy.cloudphotos.top
# Expected: 172.188.17.176
```

---

## Step 2 — Upload Repo to VM

From your local machine (Windows PowerShell):

```powershell
scp -i "C:\Users\zhangchi\Desktop\CloudPhoto\cloudphotoKey.pem" -r `
  "D:\Project\ProjectCode\MySource\NetworkGateway" `
  zhangchi@172.188.17.176:/tmp/sing-box-proxy
```

SSH into the VM:
```bash
ssh -i "C:\Users\zhangchi\Desktop\CloudPhoto\cloudphotoKey.pem" zhangchi@172.188.17.176
```

Move to final location:
```bash
sudo mv /tmp/sing-box-proxy /opt/sing-box-proxy
cd /opt/sing-box-proxy
```

---

## Step 3 — Install Docker

```bash
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker zhangchi
newgrp docker
docker info   # confirm no sudo required
```

---

## Step 4 — Generate Reality Keys

```bash
cd /opt/sing-box-proxy
bash scripts/generate-keys.sh --update
```

This generates an Ed25519 keypair, UUID, and short_id, then auto-patches `sing-box/config.json`.

**Output recorded from this deployment:**
```
UUID:        cb05dd25-3e20-427a-a8ed-2500fb0bbf60
PrivateKey:  wNDQoRngIcmU_86FlDYFKLjvqJ9LdX7_HtnEvcjiq3A  ← server only
PublicKey:   gl34NJ6lERc4C9rBdySq9_av-q2jeI-A7vov93Tmkk8  ← client config
ShortID:     4c6ac400
```

To add a second device, generate an extra short_id and add it to the array in `config.json`:
```bash
openssl rand -hex 4
# Then add to "short_id": ["4c6ac400", "<new-id>"] in sing-box/config.json
# Then: docker compose restart
```

---

## Step 5 — Migrate Existing Nginx Config

Back up and patch the CloudPhoto Nginx site config:

```bash
sudo cp /etc/nginx/sites-available/cloudphoto /etc/nginx/sites-available/cloudphoto.bak

# Move cloud drive off port 443 → 4430
sudo sed -i 's/listen 443 ssl http2;/listen 4430 ssl http2;/' \
  /etc/nginx/sites-available/cloudphoto

sudo sed -i 's/listen \[::\]:443 ssl http2;/listen [::]:4430 ssl http2;/' \
  /etc/nginx/sites-available/cloudphoto

# Confirm: should show 80 and 4430 only, no 443
grep 'listen' /etc/nginx/sites-available/cloudphoto
```

---

## Step 6 — Install Nginx Stream Module + Config

```bash
# Install nginx-full (adds stream + ssl_preread modules)
sudo apt install -y nginx-full

# Install SNI routing config
sudo mkdir -p /etc/nginx/stream.d
sudo cp /opt/sing-box-proxy/nginx/stream.d/proxy-routing.conf /etc/nginx/stream.d/

# Append stream {} block to nginx.conf
sudo tee -a /etc/nginx/nginx.conf < /opt/sing-box-proxy/nginx/nginx.conf.snippet

# Test and reload
sudo nginx -t
sudo systemctl reload nginx
```

---

## Step 7 — Deploy sing-box Container

```bash
cd /opt/sing-box-proxy
docker compose up -d
docker compose ps
```

Expected output:
```
NAME       IMAGE                              STATUS    PORTS
sing-box   ghcr.io/sagernet/sing-box:latest   Up        127.0.0.1:8443->8443/tcp
```

---

## Step 8 — systemd Auto-Start

```bash
sudo cp /opt/sing-box-proxy/systemd/sing-box-proxy.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable sing-box-proxy.service
```

Two-layer restart strategy:
- Docker `restart: unless-stopped` — recovers from container crashes instantly
- systemd unit — runs `docker compose up -d` on every VM reboot

---

## Step 9 — Certificate Setup

The existing Let's Encrypt cert for `cloudphotos.top` is unaffected.
No cert is needed for `proxy.cloudphotos.top` (Reality handles its own TLS).

Certbot renewal continues to work via port 80 (HTTP-01 challenge):
```bash
sudo certbot renew --dry-run
```

---

## Step 10 — Firewall

### UFW

```bash
sudo ufw allow 22/tcp   comment 'SSH'
sudo ufw allow 80/tcp   comment 'HTTP — ACME + redirects'
sudo ufw allow 443/tcp  comment 'HTTPS — cloud drive + Reality proxy'
sudo ufw enable
```

Port 8443 is **not** opened — sing-box is localhost-only behind Nginx stream.

### Azure NSG (Inbound Rules)

| Priority | Name | Port | Source | Action |
|---|---|---|---|---|
| 100 | Allow-SSH | 22 | Your IP only | Allow |
| 110 | Allow-HTTP | 80 | Any | Allow |
| 120 | Allow-HTTPS | 443 | Any | Allow |
| 4096 | Deny-All | Any | Any | Deny |

---

## Step 11 — Mobile Client Setup (Clash Meta)

The ready-to-use config is at `clash/config.example.yaml` with keys already filled in.

### Android — Clash Meta

1. Copy `clash/config.example.yaml` to your phone (AirDrop / Google Drive / USB)
2. Open **Clash Meta** → bottom tab **Profiles**
3. Tap **+** → **Import from file** → select the yaml
4. Go to **Proxies** → select `VPS-Reality`
5. Toggle the main switch ON
6. Test: open browser → `https://cloudphotos.top` should still work

### iOS — Stash / Shadowrocket

**Stash:**
1. In Stash → **Config** tab → tap **+** → **Import from URL or File**
2. Select the yaml file
3. Enable the config → Proxies → select `VPS-Reality`

**Shadowrocket** (needs manual entry):
1. Tap **+** (top right)
2. Type: `VLESS`
3. Fill in:
   - Server: `proxy.cloudphotos.top`
   - Port: `443`
   - UUID: `cb05dd25-3e20-427a-a8ed-2500fb0bbf60`
   - Flow: `xtls-rprx-vision`
   - TLS: ON
   - SNI: `www.microsoft.com`
   - Reality Public Key: `gl34NJ6lERc4C9rBdySq9_av-q2jeI-A7vov93Tmkk8`
   - Short ID: `4c6ac400`
   - Fingerprint: `chrome`

### macOS — ClashX Meta

1. Menu bar → ClashX Meta icon → **Config** → **Open config folder**
2. Copy `clash/config.example.yaml` into the folder
3. Menu bar → **Config** → select the file
4. Menu bar → **Proxy** → `VPS-Reality`

### Client Config Quick Reference

```yaml
type:               vless
server:             proxy.cloudphotos.top
port:               443
uuid:               cb05dd25-3e20-427a-a8ed-2500fb0bbf60
flow:               xtls-rprx-vision
tls:                true
servername:         www.microsoft.com
public-key:         gl34NJ6lERc4C9rBdySq9_av-q2jeI-A7vov93Tmkk8
short-id:           4c6ac400
fingerprint:        chrome
```

---

## Verification

### On the VM

```bash
# All services running?
docker compose -f /opt/sing-box-proxy/docker-compose.yml ps
systemctl status nginx sing-box-proxy

# Port layout (expected: 80, 443, 4430 from nginx; 8443 from docker)
ss -tlnp | grep -E '80|443|4430|8443'

# Cloud drive still serving?
curl -sI https://cloudphotos.top | head -3
# Expected: HTTP/2 200

# Stream access log (shows every proxied connection)
sudo tail -f /var/log/nginx/stream_access.log

# sing-box live logs
docker compose -f /opt/sing-box-proxy/docker-compose.yml logs -f
```

### From a client machine

```bash
# DNS resolves correctly
dig +short proxy.cloudphotos.top
# Expected: 172.188.17.176

# Reality handshake — should show *.microsoft.com certificate
openssl s_client -connect proxy.cloudphotos.top:443 \
  -servername www.microsoft.com 2>&1 | grep -E 'subject|issuer|Verify'
```

---

## Troubleshooting

### sing-box container won't start

```bash
docker compose logs sing-box

# Validate config manually
docker run --rm \
  -v /opt/sing-box-proxy/sing-box:/etc/sing-box \
  ghcr.io/sagernet/sing-box check -c /etc/sing-box/config.json
```

Common causes:
- Config has leftover `REPLACE_WITH_*` placeholders → re-run `generate-keys.sh --update`
- Config not readable by UID 65534 → `chmod 644 sing-box/config.json`

### Nginx fails to reload

```bash
sudo nginx -t          # shows exact error line
sudo journalctl -u nginx --since "5 min ago"
```

Common causes:
- Cloud-drive config still has `listen 443 ssl;` → change to `listen 4430 ssl;`
- Stream module missing → `sudo apt install -y nginx-full`
- Duplicate `stream {}` block in nginx.conf → remove the extra one

### Clash Meta "connection timeout" / "handshake failed"

Check in order:
1. `dig +short proxy.cloudphotos.top` → must return `172.188.17.176`
2. Azure NSG: port 443 inbound open for Any source
3. UFW: `sudo ufw status` — port 443 allowed
4. `sudo tail /var/log/nginx/stream_access.log` — is the connection reaching the VM?
5. Clash `servername` must be `www.microsoft.com` (matches sing-box `server_name`)
6. Clash `public-key` must be `gl34NJ6lERc4C9rBdySq9_av-q2jeI-A7vov93Tmkk8`
7. Clash `short-id` must be `4c6ac400`

### cloudphotos.top returns 502 after setup

The Nginx cloud-drive config was not updated. Run:
```bash
grep 'listen' /etc/nginx/sites-available/cloudphoto
# Must show 4430, not 443
sudo systemctl reload nginx
```

### VM rebooted and sing-box not running

```bash
systemctl status sing-box-proxy
# If inactive:
sudo systemctl start sing-box-proxy
# Ensure it's enabled:
sudo systemctl enable sing-box-proxy
```

---

## Security Notes

- `sing-box/config.json` contains the PrivateKey — git-ignored, never commit it.
- Rotate keys if compromised: delete `config.json`, re-run `generate-keys.sh --update`, update all client configs, `docker compose restart`.
- SSH access: restrict NSG rule 100 to your known IP (`<your-ip>/32`).
- Container hardening: `no-new-privileges`, read-only filesystem, UID 65534 (nobody), no extra capabilities.
- Log rotation: Docker json-file driver, 10 MB × 3 files.
- TLS 1.2/1.3 enforced on cloud drive (see `cloud-drive.conf.example`).
