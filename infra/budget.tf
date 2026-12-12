data "google_project" "this" {
  project_id = var.project_id
  # No depends_on: the Resource Manager API it needs is enabled before the first
  # plan (README). Depending on the APIs would defer this read, and show the
  # budget as changing, whenever the API list changes.
}

# Emails the billing account's admins at 50% and 100% of the monthly budget,
# in the billing account's currency. It does not stop spending.
resource "google_billing_budget" "this" {
  provider = google.billing

  billing_account = var.billing_account
  display_name    = "private-dns"

  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]
  }

  amount {
    specified_amount {
      units = tostring(var.budget_amount)
    }
  }

  dynamic "threshold_rules" {
    for_each = [0.5, 1.0]
    content {
      threshold_percent = threshold_rules.value
    }
  }

  depends_on = [google_project_service.this]
}
