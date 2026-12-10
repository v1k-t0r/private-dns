#!/usr/bin/env bash
# Private DNS (DoT) for Android on a small Ubuntu VM (GCP e2-micro, Oracle, any VPS).
# Installs AdGuard Home + a Let's Encrypt cert and opens the host firewall.
#
# Prereqs:
#   - Ubuntu 22.04/24.04 VM
#   - Cloud firewall allows ingress TCP 80 and 853 from 0.0.0.0/0
#   - DNS A record  <domain> -> instance public IP  (already propagated)
#
# Usage: sudo ./setup.sh dns.example.com you@example.com
set -euo pipefail

DOMAIN="${1:?usage: $0 <domain> <email>}"
EMAIL="${2:?usage: $0 <domain> <email>}"

[[ $EUID -eq 0 ]] || { echo "run as root (sudo)"; exit 1; }
export DEBIAN_FRONTEND=noninteractive

echo "==> Packages"
apt-get update -q
apt-get install -y -q certbot iptables-persistent curl

echo "==> Host firewall: allow 80 (ACME) and 853 (DoT)"
# Oracle's Ubuntu images ship an INPUT chain ending in a catch-all REJECT,
# so new rules must go *before* it, not be appended.
for port in 80 853; do
  if ! iptables -C INPUT -p tcp -m state --state NEW --dport "$port" -j ACCEPT 2>/dev/null; then
    reject_line=$(iptables -L INPUT --line-numbers -n | awk '$2=="REJECT"{print $1; exit}')
    if [[ -n "$reject_line" ]]; then
      iptables -I INPUT "$reject_line" -p tcp -m state --state NEW --dport "$port" -j ACCEPT
    else
      iptables -A INPUT -p tcp -m state --state NEW --dport "$port" -j ACCEPT
    fi
  fi
done
netfilter-persistent save

echo "==> Free port 53 from systemd-resolved's stub listener"
# Host keeps using the DHCP-provided resolver, independent of AdGuard Home.
mkdir -p /etc/systemd/resolved.conf.d
printf '[Resolve]\nDNSStubListener=no\n' > /etc/systemd/resolved.conf.d/adguardhome.conf
if [[ "$(readlink /etc/resolv.conf)" != "/run/systemd/resolve/resolv.conf" ]]; then
  mv /etc/resolv.conf /etc/resolv.conf.backup
  ln -s /run/systemd/resolve/resolv.conf /etc/resolv.conf
fi
systemctl restart systemd-resolved

echo "==> AdGuard Home"
if [[ ! -x /opt/AdGuardHome/AdGuardHome ]]; then
  curl -s -S -L https://raw.githubusercontent.com/AdguardTeam/AdGuardHome/master/scripts/install.sh | sh -s -- -v
fi

echo "==> Let's Encrypt certificate for $DOMAIN"
certbot certonly --standalone --non-interactive --agree-tos -m "$EMAIL" -d "$DOMAIN"
install -D -m 755 /dev/stdin /etc/letsencrypt/renewal-hooks/deploy/adguardhome.sh <<'EOF'
#!/bin/sh
systemctl restart AdGuardHome
EOF

cat <<EOF

Done. Next steps:
  1. From your machine:  gcloud compute ssh dns -- -N -L 3000:127.0.0.1:3000
                         (or: ssh -N -L 3000:127.0.0.1:3000 <user>@<public-ip>)
  2. Open http://localhost:3000 and run the wizard:
       - Admin web interface: 127.0.0.1, port 3000   (keep it private; port 80 is for certbot)
       - DNS server: all interfaces, port 53         (not reachable from outside: firewalled)
  3. Settings -> Encryption settings:
       - Enable encryption, server name: $DOMAIN
       - HTTPS port: 0 (disabled)   DNS-over-TLS port: 853
       - Certificate path: /etc/letsencrypt/live/$DOMAIN/fullchain.pem
       - Private key path: /etc/letsencrypt/live/$DOMAIN/privkey.pem
  4. Filters -> DNS blocklists: enable/add lists.
  5. Android: Settings -> Network & internet -> Private DNS -> $DOMAIN
EOF
