# Security

## Reporting a vulnerability

Please report security issues privately through GitHub:
**Security → Report a vulnerability** on this repository. Don't open a public issue.

This is a personal project, maintained on a best-effort basis.

## What is exposed

| Surface | Exposure | Protection |
|---|---|---|
| DNS-over-TLS, TCP 853 | Internet | Let's Encrypt certificate; only listed ClientIDs (SNI) get answers, others get `REFUSED` |
| SSH, TCP 22 | `ssh_source_ranges` only (your IP) | Key-only login for the `ansible` user |
| AdGuard Home admin UI | `127.0.0.1:3001` on the VM | Reached only through an SSH tunnel (`make tunnel`); basic auth |
| Plain DNS, port 53 | Not exposed | No firewall rule |
| RDP | Not exposed | Default rule imported and disabled |

The ClientID is not a secret: it travels in clear text in the TLS handshake (SNI). It
keeps out scanners and strangers, not someone who can watch your traffic.

## Secrets

| Secret | Where it lives | Who can read it |
|---|---|---|
| DuckDNS token | Secret Manager `duckdns-token` | You, and the VM's service account (`secretAccessor` on this secret only) |
| AdGuard Home admin password | Secret Manager `adguard-admin-password` | You; the VM only stores its bcrypt hash |
| OpenTofu state | `gs://<PROJECT>-tfstate`, versioned, public access prevented | Project owners |
| Personal settings | Gitignored `infra/terraform.tfvars` and `ansible/group_vars/all/local.yml` | Your machine only |

No secret value is ever stored in this repository, in the state, or on the command line:
`make duckdns-token` prompts without echo, `make adguard-password` generates the
password directly into Secret Manager, and old secret versions are destroyed.

The VM's service account has only `secretAccessor` on the DuckDNS token and
`logging.logWriter` (for the health check).

## Supply chain

- OpenTofu instead of HashiCorp Terraform, and OpenTofu's own build of the Google
  provider, pinned to a release from before the HashiCorp signing-key incident, with
  lock-file hashes checked and `-lockfile=readonly` (see README, "Why OpenTofu").
- The AdGuard Home release download is pinned by SHA-256 in
  `ansible/group_vars/all/main.yml`.
- OS packages come from Ubuntu's archive; security updates install automatically
  (unattended-upgrades, no automatic reboots). When an update (usually a kernel) needs
  a reboot to take effect, the daily health check sends a *reboot pending* e-mail
  naming the packages, daily until you reboot.

## If something leaks

| Leaked | Do |
|---|---|
| DuckDNS token | Regenerate it on duckdns.org, then `make duckdns-token` |
| Admin password | `make adguard-password && make deploy` |
| A ClientID | Replace it in `adguard_client_ids`, `make deploy`, update the device |
| SSH key | Replace `ssh_public_key_path`, `make plan && make apply` |
