# Alerts by e-mail, so a broken resolver is noticed before the phone loses DNS
# (Android doesn't fall back to another resolver when Private DNS is set).
#
# Cost: uptime checks are free up to 1M executions/project/month (this one is
# ~26k). Alerting isn't billed before 2027-09-01; after that, policies on uptime
# metrics stay free and log-match conditions return no points.

resource "google_monitoring_notification_channel" "email" {
  display_name = "private-dns alerts"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
  user_labels = local.labels

  depends_on = [google_project_service.this]
}

# DNS-over-TLS port, reached by hostname from 3 regions every 5 minutes. Going
# through DNS also catches a DuckDNS outage or a wrong A record, not only a dead
# VM. It checks that 853 accepts connections; the VM's daily check (below)
# covers the certificate and real answers.
resource "google_monitoring_uptime_check_config" "dot" {
  display_name     = "private-dns DoT port 853"
  period           = "300s"
  timeout          = "10s"
  selected_regions = ["EUROPE", "USA_VIRGINIA", "USA_OREGON"]
  user_labels      = local.labels

  tcp_check {
    port = 853
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = var.dns_check_hostname
    }
  }

  depends_on = [google_project_service.this]
}

resource "google_monitoring_alert_policy" "dot_down" {
  display_name          = "private-dns: DoT port 853 unreachable"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.email.id]
  user_labels           = local.labels

  conditions {
    display_name = "Uptime check failing in 2+ regions"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.dot.uptime_check_id}\" AND resource.type=\"uptime_url\""
      duration        = "600s"
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      aggregations {
        alignment_period     = "1200s"
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.*"]
      }
      trigger {
        count = 1
      }
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = <<-EOT
      Port 853 on ${var.dns_check_hostname} has been unreachable from 2+ regions for 10 minutes.
      Phones using it as Private DNS have no DNS: switch them to *Automatic* until it's fixed.

      Check, in order: the VM is running (`gcloud compute instances list`); DuckDNS resolves
      the name to the VM's IP (`dig +short ${var.dns_check_hostname}`); AdGuard Home is up
      (`sudo journalctl -u AdGuardHome -n 50` on the VM); billing is active.
    EOT
  }
}

# Written daily by dns-health-check on the VM (ansible/templates/): ERROR when
# the certificate has under 14 days left (renewal is failing) or a real DoT
# query, made as a device would, fails.
# The daily health check (ansible/templates/dns-health-check.sh.j2) logs INFO when
# healthy, WARNING when only a reboot is pending, ERROR when something is broken.
# A policy's severity is fixed, hence one policy per level. "$${...}" is a literal
# "${...}" for Cloud Monitoring to fill in from the log entry.
locals {
  health_log = "logName=\"projects/${var.project_id}/logs/dns-health\""
}

resource "google_monitoring_alert_policy" "health_check" {
  display_name          = "private-dns: daily health check failed"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = [google_monitoring_notification_channel.email.id]
  user_labels           = local.labels

  conditions {
    display_name = "dns-health ERROR log entry"
    condition_matched_log {
      filter = "${local.health_log} AND severity>=ERROR"
      label_extractors = {
        message = "REGEXP_EXTRACT(textPayload, \"(.*)\")"
      }
    }
  }

  alert_strategy {
    notification_rate_limit {
      period = "3600s"
    }
    auto_close = "172800s"
  }

  documentation {
    mime_type = "text/markdown"
    subject   = "private-dns: daily health check failed"
    content   = <<-EOT
      **$${log.extracted_label.message}**

      Most likely the certificate isn't renewing: on the VM,
      `sudo tail -50 /var/log/letsencrypt/letsencrypt.log`, then `sudo certbot renew`.
      Re-run the check with `sudo systemctl start dns-health-check`.
    EOT
  }

  depends_on = [google_project_service.this]
}

resource "google_monitoring_alert_policy" "reboot_pending" {
  display_name          = "private-dns: reboot pending"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = [google_monitoring_notification_channel.email.id]
  user_labels           = local.labels

  conditions {
    display_name = "dns-health WARNING log entry"
    condition_matched_log {
      filter = "${local.health_log} AND severity=WARNING"
      # "DNS OK, but reboot pending for: pkg1 pkg2 (run: sudo reboot)" -> "pkg1 pkg2"
      label_extractors = {
        packages = "REGEXP_EXTRACT(textPayload, \"reboot pending for: ([^(]*[^( ])\")"
      }
    }
  }

  alert_strategy {
    notification_rate_limit {
      period = "3600s"
    }
    # The check runs daily, so this repeats daily until the reboot.
    auto_close = "86400s"
  }

  documentation {
    mime_type = "text/markdown"
    subject   = "private-dns: reboot pending for $${log.extracted_label.packages}"
    content   = <<-EOT
      DNS works, but these updates take effect only after a reboot:
      **$${log.extracted_label.packages}**

      At a quiet time: `ssh ansible@<ip> sudo reboot` (about a minute without DNS).
      This e-mail repeats daily until then.
    EOT
  }

  depends_on = [google_project_service.this]
}
