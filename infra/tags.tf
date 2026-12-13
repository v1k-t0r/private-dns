# Cost-allocation tags: the labels (local.labels) again, as tags bound to the
# project. Every resource in the project inherits them, including those that
# can't carry labels (firewall rules, APIs, the service account), and every
# line of the billing export carries them.

resource "google_tags_tag_key" "this" {
  for_each   = local.labels
  parent     = "projects/${var.project_id}"
  short_name = each.key
  depends_on = [google_project_service.this]
}

resource "google_tags_tag_value" "this" {
  for_each   = local.labels
  parent     = google_tags_tag_key.this[each.key].id
  short_name = each.value
}

resource "google_tags_tag_binding" "project" {
  for_each  = local.labels
  parent    = "//cloudresourcemanager.googleapis.com/projects/${data.google_project.this.number}"
  tag_value = google_tags_tag_value.this[each.key].id
}
