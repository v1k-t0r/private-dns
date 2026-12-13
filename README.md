# Private DNS (ad blocking) for Android on Google Cloud Free Tier

AdGuard Home on an Always Free GCP `e2-micro` VM, reachable over DNS-over-TLS
(port 853) so Android's **Private DNS** setting can use it.

- `infra/`: **OpenTofu** code for the VM, static IP and firewall, run through
  **Terragrunt**, which also creates the state bucket.
- `ansible/`: playbook that installs and configures AdGuard Home and the
  Let's Encrypt certificate. No manual setup wizard is needed.

## Why OpenTofu, not Terraform

On 2026-12-05 HashiCorp's CI was breached and release-signing secrets plus the
`terraform-provider-google` CI credentials were exposed
([HCSEC-2026-64](https://discuss.hashicorp.com/t/hcsec-2026-64-security-update-regarding-hashicorp-ci-systems-updated-december-9-2026/78844),
[Aikido write-up](https://www.aikido.dev/blog/stolen-hashicorp-release-keys-users-at-risk)).
So this repo:

- uses `tofu`, never HashiCorp's `terraform` binary. `infra/terragrunt.hcl` sets
  `terraform_binary = "tofu"`, so Terragrunt can't pick `terraform` even if both are
  installed. Terragrunt itself is made by Gruntwork, not HashiCorp;
- gets the Google provider from registry.opentofu.org, which serves **OpenTofu's own
  build** (`opentofu/terraform-provider-google`, signed with OpenTofu's key), not
  HashiCorp's binaries;
- pins it to **8.12.0**, published 2026-11-17, before the incident. The committed
  `infra/.terraform.lock.hcl` hashes were checked against that release's SHA256SUMS;
- runs `make init` with `-lockfile=readonly`, so no different provider can sneak in.

**Don't run `tofu init -upgrade` or bump the provider** until HashiCorp confirms remediation.

## Free tier rules

The Always Free tier covers **one** `e2-micro` per month. The code enforces these rules:

| Item | Free limit | In this repo |
|---|---|---|
| Region | `us-east1`, `us-central1`, `us-west1` | Validated; default is `us-east1` (closest to Europe) |
| Disk | 30 GB **standard** persistent disk per billing account | `pd-standard`, 10 GB (image minimum), leaving 20 GB for other projects |
| Egress | 1 GB/month | DNS for a phone or two uses ~50–150 MB |
| External IPv4 | — | Google may charge ~$3/month. Watch the first bill |
| State bucket | 5 GB-months of Cloud Storage in `us-central1` | One state file of a few KB |
| Secret Manager | 6 active secret versions, 10,000 accesses a month | 2 secrets; `make` keeps one version each |
| Monitoring and Logging | 1M uptime-check executions a month; 50 GiB of logs; alerting unbilled before 2027-09-01 | ~26k executions, one log line a day (see "When the server is down") |

---

## 0. Tools

```bash
# Fedora: sudo dnf install opentofu ansible-core google-cloud-cli
# Terragrunt: https://terragrunt.gruntwork.io/docs/getting-started/install/ (tested with 1.0.4)
tofu version           # OpenTofu, not Terraform
terragrunt --version
ansible-playbook --version
gcloud version
```

You also need an SSH key at `~/.ssh/id_ed25519.pub` (create one with `ssh-keygen -t ed25519`).

## 1. GCP project

1. Sign up at <https://cloud.google.com/free> and create a **billing account** (card required).
2. Create a project and let OpenTofu use your credentials:

```bash
gcloud auth login
gcloud auth application-default login      # credentials for OpenTofu

PROJECT=private-dns-$RANDOM; echo $PROJECT  # must be globally unique
gcloud projects create $PROJECT
gcloud billing accounts list                # copy ACCOUNT_ID
gcloud billing projects link $PROJECT --billing-account=<ACCOUNT_ID>

# OpenTofu reads the project number through this API (for the budget), so it must be
# on before the first plan. OpenTofu enables everything else.
gcloud services enable cloudresourcemanager.googleapis.com --project=$PROJECT
```

The budget alert is created by OpenTofu in step 2 (see below), not by hand.

## 2. Infrastructure

```bash
cp infra/terraform.tfvars.example infra/terraform.tfvars
# set project_id, owner, billing_account (the ACCOUNT_ID from step 1),
# ssh_source_ranges (your IPv4 as ["x.x.x.x/32"]; the example file shows how to find it),
# alert_email and dns_check_hostname (a device name, <client-id>.<dns_domain>)

make label-project  # once: cost-allocation labels on the project itself
make init           # first run: creates the state bucket (confirm with y), verifies the pinned provider
make plan           # review: 35 to add (APIs, network, VM, service account and its permissions,
                    # secrets, monitoring, budget, project tags), and Google's default RDP and SSH firewall
                    # rules imported and changed
make apply          # applies exactly the reviewed plan
make ip             # the static IP
```

**State** is kept in the bucket `gs://<PROJECT>-tfstate` (prefix `private-dns`), not on
your disk. Terragrunt creates it on the first `make init` (see `infra/terragrunt.hcl`):
- OpenTofu doesn't manage the bucket, because it holds OpenTofu's own state;
- it's in `us-central1`, which is in the Cloud Storage free tier;
- versioning is on, so an older state can be restored;
- uniform bucket-level access is on, and public access is blocked. Terragrunt can't set
  the public access block itself, so an after-init hook enforces it with `gcloud`;
- it carries the same cost-allocation labels, with `managed-by=terragrunt`;
- the GCS backend locks the state while a plan or apply runs.

Terragrunt runs OpenTofu from a copy in `infra/.terragrunt-cache/` (gitignored), where it
generates `backend.tf`. Always go through `make` (or `terragrunt`), not plain `tofu` in `infra/`.

This creates:
- a static IP;
- firewall rule `allow-dot`: only TCP 853 (DoT). No port 80, because the certificate
  uses DNS-01 (see below). Port 53 stays closed;
- Google's own `default-allow-rdp` rule (Windows remote desktop, 3389, open to the
  internet) is adopted and kept **disabled**; re-enabling it shows up in `make plan`;
- Google's own `default-allow-ssh` rule is adopted and narrowed from the whole internet to
  `ssh_source_ranges`. The value is only in your gitignored `terraform.tfvars`. If your IP
  changes, SSH (and `make deploy`) stops working until you update it; DNS isn't affected;
- the e2-micro VM running Ubuntu 24.04 on a 10 GB disk, with your SSH key for user `ansible`;
- the VM's own service account `dns-vm`, used instead of the Compute Engine default
  account (which has Editor on the project). Its only permissions: reading the DuckDNS token
  secret, and writing log entries (for the daily health check);
- two Secret Manager secrets, both empty until you add values (steps 3 and 4). The values
  are never in the OpenTofu code or state:
  - `duckdns-token`: the VM can read it;
  - `adguard-admin-password`: only you can read it. Ansible reads it on your machine;
- **monitoring with e-mail alerts** to `alert_email` (see "When the server is down" below);
- a **budget alert** for the project: emails the billing account's admins at 50% and 100%
  of `budget_amount` a month (default 1, in your billing account's currency). It doesn't
  stop spending; it tells you that something has started costing money.

**Cost-allocation labels**: `app`, `environment`, `cost-center`, `managed-by` and `owner`
are set on the VM, its boot disk, the static IP, both secrets, the monitoring resources
(uptime check, alert policies, e-mail channel), the state bucket and the project.
Change them in `terraform.tfvars` (`labels`, `owner`). To group costs by them, use
Billing → Reports → *Group by: Label*. Labels apply only to costs incurred after they're
set. Firewall rules, enabled APIs, the service account and the budget can't carry labels,
but they cost nothing.

**Project tags**: the same keys and values (`labels` plus `owner`) are also created as
tags and bound to the project (`infra/tags.tf`), so every resource in it inherits them,
including those without labels. Billing reports and the billing export can group costs by
them too.

## 3. DuckDNS name

Sign in at <https://www.duckdns.org> and create a subdomain, e.g. `myname`. Your hostname is
`myname.duckdns.org`.

Store the **token** shown at the top of the page in Secret Manager:

```bash
make duckdns-token    # paste the token at the prompt; it isn't echoed or kept in shell history
```

You don't need to set the IP on duckdns.org: the playbook points the A record at the VM.

## 4. AdGuard Home

Put your personal settings in `ansible/group_vars/all/local.yml`. It's gitignored, so your
domain, email, admin username and device names stay out of git:

```bash
cp ansible/group_vars/all/local.yml.example ansible/group_vars/all/local.yml
```

```yaml
dns_domain: myname.duckdns.org
letsencrypt_email: you@example.com
adguard_admin_user: admin   # AdGuard Home admin login
adguard_client_ids:         # devices allowed to use the resolver (see "Allowed devices")
  - phone
```

Shared settings (upstreams, blocklists, the AdGuard Home version with its checksum) are in
`ansible/group_vars/all/main.yml`, which is committed.

```bash
make adguard-password   # generates a random 32-character admin password into Secret Manager
make deploy
```

The playbook:
1. checks the variables, reads the admin password from Secret Manager, and sets the
   DuckDNS A record to the VM's IP if it differs;
2. frees port 53 from `systemd-resolved`;
3. gets a Let's Encrypt **wildcard** certificate for `*.<dns_domain>` with the **DNS-01**
   challenge (details below), and installs a renewal hook that restarts AdGuard Home;
4. installs AdGuard Home from its GitHub release, verified against a pinned SHA-256;
5. does the initial setup through the API. The admin UI listens only on `127.0.0.1:3001` on the VM;
6. resets the admin login if the password in Secret Manager or `adguard_admin_user` changed;
7. enables DoT on 853 (DoH/DoQ off), allows only the devices in `adguard_client_ids`, sets
   the upstreams and optimistic cache, and adds blocklists;
8. checks, from the VM, that the certificate is valid for your first device's hostname;
9. installs the daily health check (see "When the server is down") and runs it once.

**How the certificate works.** Let's Encrypt asks for proof that you control the name.
With DNS-01, certbot's `--manual` mode calls `/etc/letsencrypt/duckdns-hook.sh`
(from `ansible/templates/`). The hook:
- sets a TXT record through DuckDNS's API;
- waits until DuckDNS's nameserver serves it, then lets Let's Encrypt check it;
- clears the record afterwards.

No inbound port is needed, and no third-party certbot plugin is installed.

**Where the DuckDNS token lives.** Only in Secret Manager. Every DuckDNS call (the A record,
the certificate TXT record) goes through `/usr/local/sbin/duckdns-update` on the VM. That
script reads the token with the VM's service account at that moment, so it never touches
the VM's disk and never passes through Ansible. Tokens go to `curl` through stdin, so they
don't show in `ps`.

Any process on the VM can ask the metadata server for the service account's credentials,
and those credentials can read the token. So if the VM is ever compromised, regenerate the
token on duckdns.org and run `make duckdns-token` again.

**Where the admin password lives.** Only in Secret Manager.
- **How Ansible gets it:** the playbook reads it once per run on your machine, with your
  own `gcloud` login, and hides it from the output. It never sits in an environment
  variable or a file, and the VM can't read it.
- **What AdGuard Home keeps:** only a bcrypt hash of it.
- **Rotating it:** run `make adguard-password`, then `make deploy`. AdGuard Home has no
  API for changing the password, so when the login is rejected, the playbook writes
  the username and the new hash into `AdGuardHome.yaml` and restarts AdGuard Home. That's the reset method
  AdGuard's own docs describe. If you change the password in the UI instead, the next
  `make deploy` resets it to the one in Secret Manager.

It's idempotent: edit `group_vars/all/main.yml` or `local.yml` and run `make deploy` again to apply changes.

**Dry run:** `make check` shows what `make deploy` would change, without changing anything:
file diffs on the VM, plus *Would …* tasks that print the current and wanted AdGuard Home
settings (TLS, allowed clients, upstreams, blocklists) and the DuckDNS A record. It needs a
VM that was deployed once. If a login reset is pending, it stops after reporting that.

**Admin UI:** run `make tunnel`, then open <http://localhost:3000>. Log in as your
`adguard_admin_user`, with the password from `make adguard-password-show`.

## 5. Test from your computer

Use a device hostname, `<client-id>.myname.duckdns.org`: the bare name is refused.

```bash
# -verify_hostname makes openssl check the name, as Android does; without it,
# "Verify return code: 0" only means the chain is trusted
openssl s_client -connect phone.myname.duckdns.org:853 -servername phone.myname.duckdns.org \
  -verify_hostname phone.myname.duckdns.org </dev/null 2>/dev/null | grep 'Verify return code'
# → Verify return code: 0 (ok)

# kdig is in the knot-dnsutils / knot package. It sends the @hostname as SNI, so the
# ClientID arrives. Plain +tls doesn't verify the certificate; add +tls-ca for that.
kdig +tls @phone.myname.duckdns.org example.com          # → a real IP
kdig +tls @phone.myname.duckdns.org doubleclick.net      # → 0.0.0.0 (blocked)
kdig +tls @myname.duckdns.org example.com                # → REFUSED (no ClientID)
```

## 6. Android

Settings → **Network & internet** → **Private DNS** → *Private DNS provider hostname*
→ `phone.myname.duckdns.org` (the device's ClientID, then your DuckDNS name) → Save.
(Samsung: Settings → Connections → More connection settings → Private DNS.)

To check it works from the phone:
1. Browse a few sites. In the admin UI (`make tunnel`), **Query Log** should show the
   phone's queries, with ad and tracker domains marked as blocked.
2. In the phone's browser, open `doubleclick.net`. It should fail to load, because
   AdGuard Home answers `0.0.0.0` for it.
3. **Dashboard** shows the totals: queries and the share blocked.

> ⚠️ With a hostname set, Android does **not** fall back to another resolver. If the
> server is down, the phone has no internet until you set Private DNS back to *Automatic*.
> See "When the server is down" below.

## When the server is down

The server recovers from the common failures on its own: AdGuard Home restarts within 10 s if
it crashes (`Restart=always`), GCP live-migrates the VM during host maintenance and restarts it
if it crashes, and OS updates never reboot it unattended. For the rest, you get an e-mail at
`alert_email` before you'd notice on the phone:

| Alert | Catches | How |
|---|---|---|
| *DoT port 853 unreachable* | VM down, AdGuard Home down, a bad deploy, billing suspended, **DuckDNS down or pointing elsewhere** | Uptime check from 3 regions every 5 min, by hostname (`dns_check_hostname`); fires when 2+ regions fail for 10 min |
| *daily health check failed* | **Certificate renewal failing** (under 14 days left; certbot renews at 30), certificate or allow-list problems, AdGuard Home not answering | `dns-health-check` on the VM (a short shell script, `ansible/templates/dns-health-check.sh.j2`), daily: one real DoT query as your first device with `kdig`, verifying the certificate like Android, plus an expiry check with `openssl`. Writes to Cloud Logging (`dns-health`) with `gcloud`; an ERROR entry triggers the alert, with the reason in the e-mail |
| *reboot pending for &lt;packages&gt;* | An installed update (usually a kernel) waits for a reboot; DNS still works | The same daily check finds `/var/run/reboot-required` and logs a WARNING; the e-mail names the packages. Repeats daily until you `ssh ansible@<ip> sudo reboot` at a quiet time (about a minute without DNS) |

All cost nothing: uptime checks are free up to 1M executions a month per project (this is
~26k), and Google doesn't bill alerting before 2027-09-01; after that, uptime-metric policies
stay free and log-match conditions return no billed points.

### Check that it all works

After a deploy, or whenever you want to be sure:

```bash
# Drift: the VM matches the playbook when this reports changed=0
make check

# The health check's last result, and when it runs next
ssh ansible@$(make -s ip) 'sudo journalctl -u dns-health-check -n 3 -o cat; systemctl list-timers dns-health-check.timer'

# Run it now (exit status 0 = healthy; the result is also logged)
ssh ansible@$(make -s ip) sudo systemctl start dns-health-check

# Its entries in Cloud Logging: INFO when healthy, WARNING when a reboot is pending,
# ERROR when something is broken (each sends its own alert e-mail)
gcloud logging read 'logName="projects/<PROJECT>/logs/dns-health"' --project=<PROJECT> --limit=5 --freshness=7d

# Monitoring resources
gcloud monitoring uptime list-configs --project=<PROJECT>
gcloud alpha monitoring policies list --project=<PROJECT> --format='table(displayName,enabled)'
```

In the Console: **Monitoring → Uptime checks** shows the pass rate per region, **Monitoring →
Alerting** the policies and any open incidents.

**Test the alert e-mail end to end** (once, after the first deploy): write a fake failure. You
should get an e-mail within a few minutes; the incident closes itself after 2 days.

```bash
gcloud logging write dns-health "TEST: ignore, checking the alert e-mail" --severity=ERROR --project=<PROJECT>
```

**On the phone:** install a Quick Settings tile app for Private DNS (several open-source ones
are on F-Droid; most need a one-time `adb` permission grant). Then switching to *Automatic*
during an outage, and back afterwards, is one tap instead of a trip through Settings.

---

## Maintenance

| What | How |
|---|---|
| Cert renewal | Automatic (certbot timer, DNS-01 through the same hook). Test: `ssh ansible@<ip> sudo certbot renew --dry-run` |
| DuckDNS token changed | `make duckdns-token`. The VM uses the new version immediately. Older versions are destroyed, which keeps you within the free tier's 6 active versions |
| Rotate the admin password | `make adguard-password && make deploy` |
| Add or remove a device | Edit `adguard_client_ids` in `local.yml`, then `make deploy` (see "Allowed devices") |
| Rename the admin user | Change `adguard_admin_user` in `local.yml`, then `make deploy` (rewritten like a password reset) |
| OS security updates | Automatic (unattended-upgrades), never rebooting on their own. You get a *reboot pending* e-mail naming the packages when one is needed: `ssh ansible@<ip> sudo reboot` |
| AdGuard Home upgrade | Set `adguard_version` and `adguard_sha256` (from the release's `checksums.txt`), then `make deploy` |
| Config changes | Edit `ansible/group_vars/all/main.yml` (shared) or `local.yml` (personal), `make check` to preview, then `make deploy` |
| Costs | Console → Billing → *Reports* |
| Tear down | `make destroy` |

To restore an older state, list the versions with
`gcloud storage ls -a gs://<PROJECT>-tfstate/private-dns/` and copy the wanted generation
back over `default.tfstate`.

## Troubleshooting

| Symptom | Check |
|---|---|
| `make init` hash mismatch | Expected if you ran `terraform` instead of `tofu`: HashiCorp's zips have different hashes. Use `tofu` |
| `make apply`: credentials error | `gcloud auth application-default login` |
| `make plan`: Cloud Resource Manager API disabled | Enable it once: `gcloud services enable cloudresourcemanager.googleapis.com --project=<PROJECT>` |
| `make apply`: permission denied on the budget | Creating a budget needs Billing Account Administrator (or Costs Manager) on the billing account |
| `make init`: can't create the bucket | The Cloud Storage API must be on: `gcloud services enable storage.googleapis.com` |
| State lock error | Usually another plan/apply still running: retry with `terragrunt --working-dir infra apply -lock-timeout=90s tfplan`. Never `force-unlock` a lock you didn't create |
| Odd Terragrunt errors after editing config | Delete `infra/.terragrunt-cache/` and run `make init` again |
| `make deploy`: SSH refused | Wait ~1 min after `apply`; check `ssh ansible@$(make -s ip)` |
| `make deploy` / `ssh`: connection times out | Your IP probably changed. Update `ssh_source_ranges` in `infra/terraform.tfvars`, then `make plan` and `make apply` |
| Playbook: fails at "Check required variables" | `ansible/group_vars/all/local.yml` must exist and set `dns_domain` (ending in `.duckdns.org`), `letsencrypt_email`, `adguard_admin_user` and a non-empty `adguard_client_ids`. If it says `gcp_project`, regenerate the inventory: `make inventory` |
| Playbook: "Read the admin password" fails | Run `make adguard-password`. Your own `gcloud` login must be active (`gcloud auth login`) |
| Playbook: "Can't read secret duckdns-token" | Run `make duckdns-token`. Check access: `gcloud secrets get-iam-policy duckdns-token` should list `dns-vm@…` |
| Playbook: "Point the DuckDNS A record" prints `KO` | Wrong token, or the subdomain isn't on your DuckDNS account. Fix it with `make duckdns-token` |
| Playbook: certbot fails | `ssh ansible@<ip> sudo tail -50 /var/log/letsencrypt/letsencrypt.log`. "TXT record not visible" means DuckDNS was slow: re-run `make deploy` |
| Playbook: 401 or 403 after the password reset | AdGuard Home blocks logins for 15 minutes after 5 failed attempts. Wait, then run `make deploy` again |
| No alert e-mails arrive | Check spam; Console → Monitoring → Alerting shows the policies and incidents. The deploy's "Run the health check once" fails if the VM can't write logs |
| Android: "Couldn't connect" | Private DNS must be `<client-id>.<dns_domain>`, with the ID in `adguard_client_ids`. Then the `kdig` test above; `ssh ansible@<ip> sudo journalctl -u AdGuardHome -n 50` |
| `kdig` / a device gets `REFUSED` | No or unknown ClientID: use `<id>.<dns_domain>` with an ID from `adguard_client_ids`, and `make deploy` after changing the list |

## Allowed devices

Only listed devices get answers; everything else is refused. Each device connects as
`<client-id>.<dns_domain>`, e.g. `phone.myname.duckdns.org`, and AdGuard Home reads the
first part as the device's **ClientID**. DuckDNS resolves every name under `myname` to the
VM, so no DNS change is needed per device.

- **Add or remove a device:** edit `adguard_client_ids` in `local.yml`, then `make deploy`.
  Then set the device's Private DNS to `<id>.<dns_domain>`. The playbook manages the list
  (Settings → DNS settings → Access settings → *Allowed clients*), so manual edits there are
  undone by the next deploy.
- **Per-device names and stats** (optional): Settings → Client settings → add a client with
  the ClientID as its identifier.
- **The ClientID isn't a password.** It's sent in clear text at the start of the TLS
  connection (SNI). It keeps out scanners and strangers who learn your hostname, not
  someone watching your traffic.

**Why the certificate is wildcard-only.** A device using `phone.myname.duckdns.org` checks
the certificate for that exact name, so the certificate is `*.myname.duckdns.org`. DuckDNS
holds **one** TXT value per subdomain, and Let's Encrypt would need two at once to also
cover `myname.duckdns.org`, so the bare name isn't in the certificate. Nothing uses it: it's
refused anyway. AdGuard Home's TLS settings show a warning that the certificate doesn't
match its server name (the bare name); that's expected and harmless.
