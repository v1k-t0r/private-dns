# Terragrunt wraps OpenTofu here for one reason: it creates the state bucket on the
# first `init`, so there's no manual bootstrap step. Terragrunt is Gruntwork's, not
# HashiCorp's, so the HashiCorp release-key incident doesn't touch it.

# Never fall back to HashiCorp's `terraform` (both may be installed): see versions.tf.
terraform_binary             = "tofu"
terraform_version_constraint = ">= 1.8"

locals {
  tfvars       = jsondecode(read_tfvars_file("${get_terragrunt_dir()}/terraform.tfvars"))
  project_id   = local.tfvars.project_id
  state_bucket = "${local.project_id}-tfstate"

  # Single source of the cost-allocation labels: passed to OpenTofu as var.labels
  # and set on the state bucket. `labels = {...}` in terraform.tfvars replaces
  # them entirely (as OpenTofu itself would, since tfvars beat Terragrunt inputs).
  labels = try(local.tfvars.labels, {
    app         = "private-dns"
    environment = "prod"
    cost-center = "personal"
    managed-by  = "opentofu"
  })
}

inputs = {
  labels = local.labels
}

# State in GCS. Terragrunt creates the bucket if missing, with versioning (so an
# older state can be restored), uniform bucket-level access and labels.
# us-central1 is in the Cloud Storage free tier. OpenTofu doesn't manage the bucket.
remote_state {
  backend = "gcs"

  generate = {
    path      = "backend.tf"
    if_exists = "overwrite_terragrunt"
  }

  config = {
    project                   = local.project_id
    location                  = "us-central1"
    bucket                    = local.state_bucket
    prefix                    = "private-dns"
    enable_bucket_policy_only = true
    gcs_bucket_labels = merge(local.labels, {
      owner      = local.tfvars.owner
      managed-by = "terragrunt"
    })
  }
}

terraform {
  # The provider must match the committed lock file (see versions.tf).
  extra_arguments "readonly_lock" {
    commands  = ["init"]
    arguments = ["-lockfile=readonly"]
  }

  # Terragrunt can't set public access prevention when it creates the bucket, so
  # enforce it after every init. Idempotent.
  after_hook "state_bucket_public_access_prevention" {
    commands = ["init"]
    execute = [
      "gcloud", "storage", "buckets", "update", "gs://${local.state_bucket}",
      "--public-access-prevention", "--quiet", "--verbosity=error",
    ]
  }
}
