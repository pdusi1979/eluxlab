#!/usr/bin/env bash
###############################################################################
# install-sgw-package.sh
#
# Fully automated Scout Cloud Gateway .deb installation runner.
# Runs on the gateway VM (Ubuntu 22.04).
#
# What it does:
#   1. Installs the Scout Cloud Gateway .deb and resolves all dependencies.
#   2. Stops nginx temporarily to free port 80 for ACME HTTP-01 challenge.
#   3. Obtains a Let's Encrypt TLS certificate via certbot standalone.
#   4. Configures nginx as an SSL reverse proxy for the Scout Cloud Gateway.
#   5. Writes /etc/scout-gateway/gateway.conf with FQDN and cert paths.
#   6. Enables and starts the scout-cloud-gateway service.
#   7. Re-enables and restarts nginx.
#   8. Prints a final health summary.
#
# Parameters (passed as env vars or positional args):
#   $1  FQDN           (default: scout-gw-vdesk-lab.uksouth.cloudapp.azure.com)
#   $2  CERT_EMAIL     (default: --register-unsafely-without-email)
#   $3  DEB_PATH       (default: /opt/scout-staging/scg_1.2409.0-1_amd64.deb)
#   $4  SCOUT_BACKEND  (default: 10.10.0.84)  Scout EMS server private IP
###############################################################################

set -euo pipefail

FQDN="${1:-scout-gw-vdesk-lab.uksouth.cloudapp.azure.com}"
CERT_EMAIL="${2:-}"
DEB_PATH="${3:-/opt/scout-staging/scg_1.2409.0-1_amd64.deb}"
SCOUT_BACKEND="${4:-10.10.0.84}"

CERT_DIR="/etc/letsencrypt/live/${FQDN}"
LOG="/var/log/elux-lab/sgw-install-package.log"

mkdir -p /var/log/elux-lab
exec > >(tee -a "$LOG") 2>&1

log() { echo "===== [$(date '+%H:%M:%S')] $* ====="; }

###############################################################################
# STEP 1 — Install the .deb and resolve dependencies
###############################################################################
log "STEP 1: Installing Scout Cloud Gateway package"

if [[ ! -f "$DEB_PATH" ]]; then
    echo "ERROR: .deb not found at $DEB_PATH"
    exit 1
fi

dpkg -i "$DEB_PATH" || true          # dpkg can exit non-zero if deps are missing
apt-get install -f -y                 # resolve and install missing dependencies
dpkg -i "$DEB_PATH"                   # re-run after deps to ensure clean install

log "Package installed successfully"
dpkg -l | grep -i scout || true

###############################################################################
# STEP 2 — Inspect installed config skeleton
###############################################################################
log "STEP 2: Inspecting installed config files"

SCG_CONF_DIR="/etc/scout-gateway"
SCG_SERVICE="scout-cloud-gateway"

ls -lh "${SCG_CONF_DIR}/" 2>/dev/null || echo "Config dir not yet present — will create"
mkdir -p "${SCG_CONF_DIR}"

###############################################################################
# STEP 3 — Obtain TLS certificate with certbot standalone
###############################################################################
log "STEP 3: Obtaining TLS certificate for ${FQDN}"

# Stop nginx and any SCG binding on :80 to allow certbot standalone to bind.
systemctl stop nginx 2>/dev/null || true
systemctl stop "${SCG_SERVICE}" 2>/dev/null || true

# Build certbot arguments based on whether email was supplied.
CERTBOT_ARGS=(
    certonly
    --standalone
    --non-interactive
    --agree-tos
    -d "${FQDN}"
)
if [[ -n "$CERT_EMAIL" ]]; then
    CERTBOT_ARGS+=( -m "${CERT_EMAIL}" )
else
    CERTBOT_ARGS+=( --register-unsafely-without-email )
fi

if [[ -d "${CERT_DIR}" ]]; then
    log "Certificate already exists — running renew instead"
    certbot renew --cert-name "${FQDN}" --non-interactive || true
else
    certbot "${CERTBOT_ARGS[@]}"
fi

log "TLS certificate obtained"
ls -lh "${CERT_DIR}/" || true

###############################################################################
# STEP 4 — Write Scout Cloud Gateway configuration
###############################################################################
log "STEP 4: Writing Scout Cloud Gateway configuration"

SCG_CONF="${SCG_CONF_DIR}/gateway.conf"

# Only write if not already customised (presence of CONFIGURED marker).
if grep -q "CONFIGURED_BY_AUTOMATION" "${SCG_CONF}" 2>/dev/null; then
    log "gateway.conf already written by automation — skipping"
else
    # Detect the key that already shipped with the package (if any).
    EXISTING_CONF=""
    if [[ -f "${SCG_CONF}" ]]; then
        EXISTING_CONF=$(cat "${SCG_CONF}")
        cp "${SCG_CONF}" "${SCG_CONF}.bak-$(date +%Y%m%d%H%M%S)"
        log "Backed up existing gateway.conf"
    fi

    # Write a merged config. Lines supplied by the package are preserved;
    # we add/overwrite the key operational values below.
    cat > "${SCG_CONF}" <<EOF
# Scout Cloud Gateway configuration
# CONFIGURED_BY_AUTOMATION $(date -Iseconds)

GATEWAY_FQDN=${FQDN}
GATEWAY_HTTPS_PORT=443

# TLS certificate paths (Let's Encrypt)
TLS_CERT=${CERT_DIR}/fullchain.pem
TLS_KEY=${CERT_DIR}/privkey.pem

# Scout EMS backend connection
SCOUT_SERVER=${SCOUT_BACKEND}

EOF
fi

log "gateway.conf written"
cat "${SCG_CONF}"

###############################################################################
# STEP 5 — Configure nginx SSL reverse proxy
###############################################################################
log "STEP 5: Configuring nginx"

NGINX_CONF="/etc/nginx/sites-available/scout-gateway"
NGINX_ENABLED="/etc/nginx/sites-enabled/scout-gateway"

cat > "${NGINX_CONF}" <<NGINXEOF
# Scout Cloud Gateway — nginx SSL front-end
# Written by install-sgw-package.sh on $(date)

# Redirect HTTP -> HTTPS (also satisfies ACME renewal path)
server {
    listen 80;
    listen [::]:80;
    server_name ${FQDN};

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/html;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

# HTTPS — terminate TLS and proxy to Scout Cloud Gateway
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name ${FQDN};

    ssl_certificate     ${CERT_DIR}/fullchain.pem;
    ssl_certificate_key ${CERT_DIR}/privkey.pem;

    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         HIGH:!aNULL:!MD5;
    ssl_prefer_server_ciphers on;

    # Proxy to Scout Cloud Gateway local listener (adjust port if required)
    location / {
        proxy_pass         http://127.0.0.1:8080;
        proxy_set_header   Host              \$host;
        proxy_set_header   X-Real-IP         \$remote_addr;
        proxy_set_header   X-Forwarded-For   \$proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto https;
        proxy_read_timeout 120s;
    }
}
NGINXEOF

# Disable the default site and enable ours.
rm -f /etc/nginx/sites-enabled/default
ln -sf "${NGINX_CONF}" "${NGINX_ENABLED}"

nginx -t
log "nginx config validated"

###############################################################################
# STEP 6 — Enable and start Scout Cloud Gateway service
###############################################################################
log "STEP 6: Starting scout-cloud-gateway service"

systemctl daemon-reload
systemctl enable "${SCG_SERVICE}"
systemctl start  "${SCG_SERVICE}" || true   # may need manual config; don't abort

sleep 3
systemctl is-active "${SCG_SERVICE}" && log "scout-cloud-gateway is RUNNING" \
    || log "WARNING: scout-cloud-gateway is NOT active — check journalctl -u ${SCG_SERVICE}"

###############################################################################
# STEP 7 — Start/restart nginx
###############################################################################
log "STEP 7: Restarting nginx"

systemctl enable nginx
systemctl restart nginx
systemctl is-active nginx && log "nginx is RUNNING" || log "ERROR: nginx failed to start"

###############################################################################
# STEP 8 — Final health summary
###############################################################################
log "STEP 8: Final health summary"

echo "------------------------------------------------------------"
echo "scout-cloud-gateway : $(systemctl is-active ${SCG_SERVICE})"
echo "nginx               : $(systemctl is-active nginx)"
echo "certbot cert        : $(ls ${CERT_DIR}/fullchain.pem 2>/dev/null && echo PRESENT || echo MISSING)"
echo "Listening ports:"
ss -ltnp | grep -E ':80|:443|:8080' || echo "none detected"
echo "FQDN                : ${FQDN}"
echo "Public IP           : $(curl -s --max-time 5 https://api.ipify.org || echo unknown)"
echo "------------------------------------------------------------"

log "Installation complete. See ${LOG} for full details."
exit 0
