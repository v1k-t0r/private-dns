variable "project_id" {
  description = "Existing GCP project ID with billing linked."
  type        = string
}

variable "billing_account" {
  description = "Billing account ID the project is linked to (XXXXXX-XXXXXX-XXXXXX)."
  type        = string

  validation {
    condition     = can(regex("^[0-9A-F]{6}-[0-9A-F]{6}-[0-9A-F]{6}$", var.billing_account))
    error_message = "Expected XXXXXX-XXXXXX-XXXXXX, without the billingAccounts/ prefix."
  }
}

variable "budget_amount" {
  description = "Monthly budget in whole units of the billing account's currency."
  type        = number
  default     = 1

  validation {
    condition     = var.budget_amount > 0 && floor(var.budget_amount) == var.budget_amount
    error_message = "Must be a positive whole number."
  }
}

variable "region" {
  description = "Must be us-east1, us-central1 or us-west1 to stay in the e2-micro free tier."
  type        = string
  default     = "us-east1"

  validation {
    condition     = contains(["us-east1", "us-central1", "us-west1"], var.region)
    error_message = "Only us-east1, us-central1 and us-west1 are covered by the Always Free e2-micro."
  }
}

variable "zone" {
  description = "Zone inside var.region."
  type        = string
  default     = "us-east1-b"
}

variable "owner" {
  description = "Who is accountable for this resource's cost (label value: lowercase letters, digits, - or _)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9_-]{0,62}$", var.owner))
    error_message = "Use a label-safe value, e.g. a username: lowercase letters, digits, - or _ (no @ or dots)."
  }
}

variable "labels" {
  description = "Cost-allocation labels applied to every labelable resource. owner is added from var.owner. Set by terragrunt.hcl (the single source of the defaults)."
  type        = map(string)

  validation {
    condition = alltrue([
      for k, v in var.labels :
      can(regex("^[a-z][a-z0-9_-]{0,62}$", k)) && can(regex("^[a-z0-9_-]{0,63}$", v))
    ])
    error_message = "GCP labels: lowercase keys starting with a letter; keys and values up to 63 chars of a-z, 0-9, - and _."
  }
}

variable "ssh_source_ranges" {
  description = "IPv4 CIDRs allowed to SSH to the VM, e.g. [\"203.0.113.7/32\"]. Set only in the gitignored terraform.tfvars; `make my-ip` prints yours."
  type        = list(string)
  # No default on purpose: the value is personal and must not be committed.

  validation {
    condition = length(var.ssh_source_ranges) > 0 && alltrue([
      for r in var.ssh_source_ranges : can(cidrhost(r, 0)) && !startswith(r, "0.0.0.0/") && !strcontains(r, ":")
    ])
    error_message = "Give one or more IPv4 CIDRs (the VM has no IPv6), e.g. \"203.0.113.7/32\". 0.0.0.0/0 would undo the restriction."
  }
}

variable "alert_email" {
  description = "Where monitoring alerts go. Set only in the gitignored terraform.tfvars."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "Expected an e-mail address."
  }
}

variable "dns_check_hostname" {
  description = "Hostname the uptime check connects to on 853: a device name, <client-id>.<dns_domain> (e.g. phone.myname.duckdns.org). Set only in terraform.tfvars."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9-]+\\.)+duckdns\\.org$", var.dns_check_hostname))
    error_message = "Expected <client-id>.<name>.duckdns.org, lowercase."
  }
}

variable "ssh_user" {
  description = "Login user created on the VM from the SSH key (used by Ansible)."
  type        = string
  default     = "ansible"
}

variable "ssh_public_key_path" {
  description = "Public key authorized for ssh_user."
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}
