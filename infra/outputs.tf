output "ip" {
  description = "Point your DNS hostname's A record here."
  value       = google_compute_address.dns.address
}

output "ansible_inventory" {
  description = "Written to ansible/inventory.ini by `make inventory`."
  value       = <<-EOT
    [dns]
    dns-vm ansible_host=${google_compute_address.dns.address} ansible_user=${var.ssh_user} gcp_project=${var.project_id}
  EOT
}

output "duckdns_token_secret" {
  description = "Secret Manager secret holding the DuckDNS token (value added with `make duckdns-token`)."
  value       = google_secret_manager_secret.duckdns_token.secret_id
}

output "adguard_admin_password_secret" {
  description = "Secret Manager secret holding the AdGuard Home admin password (value added with `make adguard-password`)."
  value       = google_secret_manager_secret.adguard_admin_password.secret_id
}
