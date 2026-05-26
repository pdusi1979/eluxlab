#!/usr/bin/env bash
###############################################################################
# install-sgw.sh
#
# cloud-init script for the Scout Cloud Gateway VM. Runs once at first boot.
# Installs OS updates first, then all prerequisite packages required for
# Scout Cloud Gateway operations, and leaves the machine ready for the
# Scout Gateway DEB installation.
#
# Error handling:
#   - set -euo pipefail: any unhandled error or undefined var aborts.
#   - trap: prints which line failed before exit.
#   - apt operations retry on transient lock contention.
#   - Logs to /var/log/cloud-init-output.log (cloud-init's default).
###############################################################################

set -euo pipefail

failure_marker="/var/log/elux-lab/sgw-bootstrap.FAILED"
mkdir -p /var/log/elux-lab

# Print a clear failure banner so the operator knows where to look.
trap 'rc=$?; echo "FATAL: line $LINENO exited with $rc. See /var/log/cloud-init-output.log" >&2; echo "$(date -Iseconds) line=$LINENO exit_code=$rc" > "$failure_marker"; exit $rc' ERR

log() { echo "===== [$(date '+%H:%M:%S')] $* ====="; }

# ---- Retry helper for apt -------------------------------------------------
# apt can fail if unattended-upgrades holds the lock at first boot.
apt_retry() {
    local i
    for i in 1 2 3 4 5; do
        if "$@"; then
            return 0
        fi
        echo "apt attempt $i failed; sleeping 20s..."
        sleep 20
    done
    echo "apt command failed after 5 attempts: $*" >&2
    return 1
}

log "Waiting for cloud-init to release apt lock"
# Wait up to 3 minutes for any auto-updater to finish.
for i in $(seq 1 18); do
    if ! fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 \
        && ! fuser /var/lib/apt/lists/lock >/dev/null 2>&1; then
        break
    fi
    echo "apt locked; waiting (attempt $i)"
    sleep 10
done

log "Updating apt cache"
export DEBIAN_FRONTEND=noninteractive
apt_retry apt-get update -y

log "Applying Ubuntu package upgrades"
apt_retry apt-get upgrade -y

log "Installing repository bootstrap packages"
apt_retry apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    gnupg \
    lsb-release \
    apt-transport-https

log "Configuring NodeSource repository (latest LTS)"
curl -fsSL https://deb.nodesource.com/setup_lts.x | bash -

log "Configuring MongoDB repository (mongodb-org latest for Ubuntu 22.04)"
curl -fsSL https://pgp.mongodb.com/server-8.0.asc | gpg --dearmor -o /usr/share/keyrings/mongodb-server-8.0.gpg
echo "deb [ signed-by=/usr/share/keyrings/mongodb-server-8.0.gpg ] https://repo.mongodb.org/apt/ubuntu jammy/mongodb-org/8.0 multiverse" > /etc/apt/sources.list.d/mongodb-org-8.0.list

log "Refreshing apt cache after repository setup"
apt_retry apt-get update -y

log "Installing prerequisite packages"
apt_retry apt-get install -y --no-install-recommends \
    mongodb-org \
    nginx \
    openvpn \
    nodejs \
    moreutils \
    logrotate \
    zip \
    openjdk-17-jre-headless \
    ufw \
    certbot \
    unzip \
    jq \
    chrony

log "Enabling time sync"
systemctl enable --now chrony

log "Enabling MongoDB and NGINX services"
systemctl enable --now mongod
systemctl enable --now nginx

log "Configuring UFW (allow SSH, HTTP, HTTPS only)"
# NSG already filters at the Azure layer; UFW is defence in depth.
ufw --force reset
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

# ---- Prepare directories for the Scout Cloud Gateway DEB you'll upload ----
log "Creating /opt/scout-staging for manual gateway DEB upload"
install -d -m 0755 /opt/scout-staging
install -d -m 0755 /etc/scout-gateway

# ---- Friendly README so future-you knows what to do ------------------------
cat >/root/NEXT-STEPS.md <<'EOF'
# Scout Cloud Gateway — manual steps

1. Download the Scout Cloud Gateway .deb from https://myelux.unicon.com (login required).
2. SCP it onto this VM:
       scp scout-cloud-gateway_<ver>_amd64.deb labadmin@<public_ip>:/opt/scout-staging/
3. Install:
       sudo dpkg -i /opt/scout-staging/scout-cloud-gateway_*.deb
       sudo apt-get install -f -y    # resolves any missing deps
4. Obtain a TLS cert (Let's Encrypt; gateway must be stopped to free :80):
       sudo systemctl stop scout-cloud-gateway || true
       sudo certbot certonly --standalone -d <your-public-fqdn> \
            --agree-tos -m you@example.com -n
5. Edit /etc/scout-gateway/gateway.conf — set FQDN, Scout server IP, cert paths.
6. Start and verify:
       sudo systemctl enable --now scout-cloud-gateway
       sudo journalctl -u scout-cloud-gateway -f
7. Register the gateway from Scout Console (Options -> Scout Cloud Gateway).
EOF

log "Bootstrap finished. See /root/NEXT-STEPS.md"
rm -f "$failure_marker"
exit 0
