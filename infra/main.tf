locals {
  labels = merge(var.labels, { owner = var.owner })
}

resource "google_project_service" "this" {
  for_each = toset([
    "billingbudgets.googleapis.com",       # the budget alert
    "cloudresourcemanager.googleapis.com", # reading the project number (enable it by hand before the first plan)
    "compute.googleapis.com",
    "iam.googleapis.com",           # the VM's own service account
    "logging.googleapis.com",       # the VM's daily health check writes here
    "monitoring.googleapis.com",    # uptime check and alerts
    "secretmanager.googleapis.com", # the DuckDNS token
  ])
  service            = each.value
  disable_on_destroy = false
}

# Static IP: the DNS A record points here, so it must survive VM restarts.
resource "google_compute_address" "dns" {
  name   = "dns-ip"
  region = var.region

  depends_on = [google_project_service.this]
}

# Only 853 = DNS-over-TLS. No port 80: the certificate uses DNS-01 via DuckDNS.
# Port 53 stays closed on purpose (an open resolver gets abused). SSH is allowed
# by the default network's rules.
resource "google_compute_firewall" "allow_dot" {
  name          = "allow-dot"
  network       = "default"
  direction     = "INGRESS"
  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["dns-server"]

  allow {
    protocol = "tcp"
    ports    = ["853"]
  }

  depends_on = [google_project_service.this]
}

# Google creates default-allow-rdp with the default network: Windows remote
# desktop (3389) open to the internet. Nothing here uses it, so it's adopted and
# kept disabled. Disabled rather than deleted: deleting an unmanaged rule needs an
# import and then a second apply, and leaves no trace; this way re-enabling it
# shows up as drift in `make plan`.
import {
  to = google_compute_firewall.default_allow_rdp
  id = "projects/${var.project_id}/global/firewalls/default-allow-rdp"
}

resource "google_compute_firewall" "default_allow_rdp" {
  name          = "default-allow-rdp"
  network       = "default"
  description   = "Allow RDP from anywhere"
  direction     = "INGRESS"
  priority      = 65534
  source_ranges = ["0.0.0.0/0"]
  disabled      = true

  allow {
    protocol = "tcp"
    ports    = ["3389"]
  }

  depends_on = [google_project_service.this]
}

# Google's default-allow-ssh opens port 22 to the whole internet. Adopted and
# narrowed to var.ssh_source_ranges, whose value lives only in the gitignored
# terraform.tfvars. If your IP changes you're locked out of SSH (DNS keeps
# working): update ssh_source_ranges and run make plan / make apply.
import {
  to = google_compute_firewall.default_allow_ssh
  id = "projects/${var.project_id}/global/firewalls/default-allow-ssh"
}

resource "google_compute_firewall" "default_allow_ssh" {
  name          = "default-allow-ssh"
  network       = "default"
  description   = "Allow SSH from the admin's IP only (see ssh_source_ranges)"
  direction     = "INGRESS"
  priority      = 65534
  source_ranges = var.ssh_source_ranges

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  depends_on = [google_project_service.this]
}

resource "google_compute_instance" "dns" {
  name         = "dns"
  machine_type = "e2-micro" # Always Free
  zone         = var.zone
  tags         = ["dns-server"]

  boot_disk {
    initialize_params {
      image = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2404-lts-amd64"
      size  = 10            # image minimum; ~4 GB used. Free tier allows 30 GB per billing account
      type  = "pd-standard" # free tier: standard only (Balanced is billed)
      # The boot disk is billed separately from the VM, and provider
      # default_labels don't reach it, so label it explicitly.
      labels = local.labels
    }
  }

  network_interface {
    network = "default"
    access_config {
      nat_ip = google_compute_address.dns.address
    }
  }

  # Its own account instead of the Compute Engine default one (which has Editor):
  # it can read the DuckDNS token secret and write log entries, nothing else.
  service_account {
    email  = google_service_account.dns_vm.email
    scopes = ["cloud-platform"] # access is limited by IAM, not by scopes
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${trimspace(file(pathexpand(var.ssh_public_key_path)))}"
  }

  lifecycle {
    # A newer image in the family must not recreate the VM.
    ignore_changes = [boot_disk[0].initialize_params[0].image]
  }

  depends_on = [google_project_service.this]
}
