# Private DNS (ad blocking) for Android on Google Cloud Free Tier

AdGuard Home on an Always Free GCP `e2-micro` VM, reachable over DNS-over-TLS
(port 853) so Android's **Private DNS** setting can use it.

Total time: ~30 min. Cost: $0 if you stay within the free tier (see the cost traps below).

## Free tier rules (read first)

The Always Free tier covers **one** `e2-micro` per month, only if **all** of these hold:

| Item | Free limit | Trap |
|---|---|---|
| Region | `us-east1`, `us-central1`, `us-west1` only | Any other region is billed. From Europe, `us-east1` has the lowest latency. |
| Disk | 30 GB **standard** persistent disk | The console defaults to *Balanced* disk, which is billed. Use `pd-standard`. |
| Egress | 1 GB/month | DNS for one or two phones uses ~50–150 MB. Fine. |
| External IPv4 | — | Google may charge ~$3/month for an in-use public IPv4. Watch the first bill. |

The $300 / 90-day new-customer trial runs at the same time; Always Free continues after it ends.

---

## 1. Account and project

1. Sign up at <https://cloud.google.com/free> and create a **billing account** (card required).
2. **Budget alert**: Console → Billing → *Budgets & alerts* → Create budget → amount `1` (USD),
   alerts at 50% / 100%. You'll get an email if anything starts costing money.
3. Install the CLI (<https://cloud.google.com/sdk/docs/install>), then:

```bash
gcloud auth login

PROJECT=private-dns-$RANDOM          # must be globally unique
gcloud projects create $PROJECT
gcloud config set project $PROJECT

gcloud billing accounts list         # copy the ACCOUNT_ID
gcloud billing projects link $PROJECT --billing-account=<ACCOUNT_ID>

gcloud services enable compute.googleapis.com
gcloud config set compute/region us-east1
gcloud config set compute/zone us-east1-b
```

## 2. Static IP and firewall

```bash
# Static IP, so the address doesn't change when the VM restarts
gcloud compute addresses create dns-ip
gcloud compute addresses describe dns-ip --format='value(address)'   # note this IP

# Allow 80 (Let's Encrypt) and 853 (DNS-over-TLS) to VMs tagged dns-server.
# Do NOT open 53.
gcloud compute firewall-rules create allow-dot \
  --network=default --direction=INGRESS --action=ALLOW \
  --rules=tcp:80,tcp:853 --source-ranges=0.0.0.0/0 --target-tags=dns-server
```

SSH (22) is already allowed on the `default` network.

## 3. VM

```bash
gcloud compute instances create dns \
  --machine-type=e2-micro \
  --image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud \
  --boot-disk-size=30GB --boot-disk-type=pd-standard \
  --address=dns-ip --tags=dns-server
```

Check SSH works (the first run creates an SSH key for you):

```bash
gcloud compute ssh dns
```

<details>
<summary>Console instead of CLI</summary>

- VPC network → IP addresses → *Reserve external static IP* → region `us-east1`.
- VPC network → Firewall → *Create firewall rule*: target tags `dns-server`,
  source `0.0.0.0/0`, TCP `80,853`.
- Compute Engine → VM instances → *Create instance*: region `us-east1`, series E2,
  machine type `e2-micro`. Boot disk: *Change* → Ubuntu 24.04 LTS (x86/64),
  disk type **Standard persistent disk**, 30 GB. Networking: network tag `dns-server`,
  external IPv4 = the reserved static IP.
</details>

## 4. Domain name

You need a hostname with an A record pointing to the static IP.

- **Own domain**: in your DNS provider, add `A  dns.example.com → <static-ip>`.
- **No domain?** Get a free subdomain at <https://www.duckdns.org>: sign in, create one
  (e.g. `myname-dns`) and set its IP to `<static-ip>`. Your hostname is `myname-dns.duckdns.org`.

Wait until it resolves:

```bash
dig +short dns.example.com     # must print <static-ip>
```

## 5. Install

From this directory:

```bash
gcloud compute scp setup.sh dns:~
gcloud compute ssh dns --command='sudo ./setup.sh dns.example.com you@example.com'
```

The script:
- allows ports 80 and 853 in the VM's own iptables (on GCP this is a no-op safety net;
  the VPC firewall rule from step 2 is what matters)
- frees port 53 from `systemd-resolved`
- installs AdGuard Home and a Let's Encrypt certificate. The certificate renews
  automatically, and AdGuard Home restarts after each renewal.

*Optional:* the VM has 1 GB RAM. If you plan to add many large blocklists, add swap:

```bash
gcloud compute ssh dns --command='sudo fallocate -l 1G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile && echo "/swapfile none swap sw 0 0" | sudo tee -a /etc/fstab'
```

## 6. Configure AdGuard Home

1. Open an SSH tunnel and keep it running:
   ```bash
   gcloud compute ssh dns -- -N -L 3000:127.0.0.1:3000
   ```
2. Browse to <http://localhost:3000> and complete the setup wizard:
   - **Admin Web Interface**: listen on `127.0.0.1`, port `3000`. It's then reachable
     only through the tunnel, and port 80 stays free for certbot.
   - **DNS server**: All interfaces, port `53`. This is safe because port 53 is blocked
     from outside.
   - Set a strong admin username and password.
3. Log in again at <http://localhost:3000> → **Settings → Encryption settings**:
   - ✅ Enable Encryption
   - Server name: `dns.example.com`
   - HTTPS port: `0` (disabled) · DNS-over-TLS port: `853` · DNS-over-QUIC port: `0`
   - Certificates → *Set a certificates file path*: `/etc/letsencrypt/live/dns.example.com/fullchain.pem`
   - Private key → *Set a private key file*: `/etc/letsencrypt/live/dns.example.com/privkey.pem`
   - Save. The certificate should show as valid.
4. **Settings → DNS settings** → Upstream DNS servers, e.g.:
   ```
   https://dns.quad9.net/dns-query
   https://cloudflare-dns.com/dns-query
   ```
   Choose *Parallel requests* and enable *Optimistic caching*, then Apply. Caching matters
   here: the server is in the US, so cached answers save the round trip to upstream.
5. **Filters → DNS blocklists** → Add blocklist → Choose from the list, e.g.
   *AdGuard DNS filter* (default), *OISD Big*, *HaGeZi's Multi PRO*.
   More lists block more but also break more sites, so start with a few.

## 7. Test from your computer

```bash
# TLS handshake on 853 works and the cert matches
openssl s_client -connect dns.example.com:853 -servername dns.example.com </dev/null | grep -E 'Verify return|subject='

# Queries over DoT (kdig is in the knot-dnsutils / knot package)
kdig +tls @dns.example.com example.com          # → a real IP
kdig +tls @dns.example.com doubleclick.net      # → 0.0.0.0 (blocked)
```

## 8. Android

Settings → **Network & internet** → **Private DNS** → *Private DNS provider hostname*
→ `dns.example.com` → Save.
(Samsung: Settings → Connections → More connection settings → Private DNS.)

To check it works, browse a few sites, then open AdGuard Home → **Query Log**. Your
phone's queries should appear there. <https://d3ward.github.io/toolz/adblock> gives a
quick blocking score.

> ⚠️ With a hostname set, Android does **not** fall back to another resolver. If the
> server is down, the phone has no internet until you set Private DNS back to *Automatic*.

---

## Maintenance

| What | How |
|---|---|
| Cert renewal | Automatic (certbot timer). Test: `sudo certbot renew --dry-run` |
| OS security updates | Automatic (unattended-upgrades). Occasionally run `sudo apt upgrade && sudo reboot` |
| AdGuard Home updates | When the admin UI shows an update banner, click Update |
| Costs | Console → Billing → *Reports*. Should stay at $0 apart from a possible IPv4 charge |
| Backup config | `gcloud compute scp dns:/opt/AdGuardHome/AdGuardHome.yaml .` (file is root-only: copy it to `~` with sudo first) |

## Troubleshooting

| Symptom | Check |
|---|---|
| `openssl` / `kdig` times out on 853 | `gcloud compute firewall-rules list`: `allow-dot` exists, and the VM has tag `dns-server` (`gcloud compute instances describe dns --format='value(tags.items)'`) |
| `setup.sh` fails at certbot | `dig +short <domain>` must return the static IP, and port 80 must be allowed by `allow-dot` |
| Android: "Couldn't connect" | `sudo ss -tlnp \| grep 853`. If nothing is listening, encryption isn't enabled or saved in AdGuard Home |
| AdGuard Home won't start | `sudo journalctl -u AdGuardHome -n 50`. Usually a port 53 conflict or a wrong cert path |
| Unexpected charges | Disk type must be `pd-standard`, region must be one of the three US ones, and only one VM may run |

## Next: lock it down to your devices

Right now anyone who learns your hostname can use your resolver. AdGuard Home can
identify clients by subdomain (`phone.dns.example.com`) and allow only known ones
(Settings → DNS settings → Access settings → Allowed clients). This needs a wildcard
certificate `*.dns.example.com`, which certbot obtains through a DNS-01 challenge with
your DNS provider's plugin.
