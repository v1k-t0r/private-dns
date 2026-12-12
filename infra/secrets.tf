# The DuckDNS token (sets the A record, and the TXT record for the DNS-01
# certificate challenge). Only the container is managed here: the value is added
# with `make duckdns-token`, so it never reaches the OpenTofu state.
# Free tier: 6 active secret versions and 10,000 access operations a month.
resource "google_secret_manager_secret" "duckdns_token" {
  secret_id = "duckdns-token"

  replication {
    auto {}
  }

  depends_on = [google_project_service.this]
}

resource "google_service_account" "dns_vm" {
  account_id   = "dns-vm"
  display_name = "DNS VM"
  description  = "Runs the AdGuard Home VM. Can only read the DuckDNS token secret."

  depends_on = [google_project_service.this]
}

# The VM's permissions: read this one secret, and write log entries (the daily
# health check, see monitoring.tf).
resource "google_secret_manager_secret_iam_member" "dns_vm_duckdns_token" {
  secret_id = google_secret_manager_secret.duckdns_token.id
  role      = "roles/secretmanager.secretAccessor"
  member    = google_service_account.dns_vm.member
}

# AdGuard Home admin password (UI and API). Only Ansible needs it, on your machine,
# reading it with your own gcloud login, so the VM gets no access to it.
# The value is generated and added with `make adguard-password`.
resource "google_secret_manager_secret" "adguard_admin_password" {
  secret_id = "adguard-admin-password"

  replication {
    auto {}
  }

  depends_on = [google_project_service.this]
}

resource "google_project_iam_member" "dns_vm_log_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = google_service_account.dns_vm.member
}
