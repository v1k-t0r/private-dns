# Terragrunt runs OpenTofu (never HashiCorp terraform) and creates the state
# bucket on first init. See infra/terragrunt.hcl and infra/versions.tf.
SHELL := /bin/bash
TG := terragrunt --working-dir infra
DUCKDNS_SECRET := duckdns-token
ADGUARD_SECRET := adguard-admin-password

# Read from infra/terraform.tfvars unless given: make label-project PROJECT_ID=...
PROJECT_ID ?= $(shell sed -n 's/^ *project_id *= *"\(.*\)".*/\1/p' infra/terraform.tfvars 2>/dev/null)
OWNER ?= $(shell sed -n 's/^ *owner *= *"\(.*\)".*/\1/p' infra/terraform.tfvars 2>/dev/null)
PROJECT_LABELS := app=private-dns,environment=prod,cost-center=personal,managed-by=gcloud,owner=$(OWNER)

.PHONY: check-project label-project duckdns-token adguard-password adguard-password-show init plan apply ip inventory deploy check tunnel destroy

check-project:
	@test -n "$(PROJECT_ID)" || { echo "Set project_id in infra/terraform.tfvars (or pass PROJECT_ID=...)"; exit 1; }
	@test -n "$(OWNER)" || { echo "Set owner in infra/terraform.tfvars (or pass OWNER=...)"; exit 1; }

# Labels the project itself, so its costs can be grouped with other projects.
# --update-labels exists only in the alpha track for projects (merges, keeps other labels).
label-project: check-project
	gcloud alpha projects update $(PROJECT_ID) --update-labels=$(PROJECT_LABELS)

# Adds the DuckDNS token to Secret Manager (after `make apply` created the
# secret). The prompt keeps it out of shell history and the process list.
duckdns-token: check-project
	@read -rsp 'DuckDNS token: ' t && echo && \
	  [[ $$t =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$$ ]] || { echo 'Not a DuckDNS token (expected a UUID)'; exit 1; }; \
	  printf %s "$$t" | scripts/secret-set.sh $(DUCKDNS_SECRET) $(PROJECT_ID)

# Generates a new random AdGuard Home admin password into Secret Manager. The next
# `make deploy` resets AdGuard Home to it. Never printed; see adguard-password-show.
adguard-password: check-project
	@openssl rand -base64 48 | tr -d '\n/+=' | head -c 32 | scripts/secret-set.sh $(ADGUARD_SECRET) $(PROJECT_ID)

# Prints the admin password, to log in at http://localhost:3000 (make tunnel).
adguard-password-show: check-project
	@gcloud secrets versions access latest --secret=$(ADGUARD_SECRET) --project=$(PROJECT_ID) --verbosity=error; echo

# First run creates gs://<project>-tfstate (asks for confirmation).
init: check-project
	$(TG) init

# Review, then `make apply` applies exactly this plan. The plan file lives in
# Terragrunt's working copy (infra/.terragrunt-cache/), next to the generated backend.
plan:
	$(TG) plan -out=tfplan

apply:
	$(TG) apply tfplan

ip:
	@$(TG) --log-level error output -raw ip

inventory:
	$(TG) --log-level error output -raw ansible_inventory > ansible/inventory.ini

deploy: inventory
	cd ansible && ansible-playbook playbook.yml

# Dry run of deploy: shows what would change on the VM and in AdGuard Home
# settings, without changing anything. Needs a VM that was deployed once.
check: inventory
	cd ansible && ansible-playbook playbook.yml --check --diff

# Admin UI at http://localhost:3000, forwarded to 127.0.0.1:3001 on the VM (Ctrl+C to close)
tunnel:
	ssh -N -L 3000:127.0.0.1:3001 $$(cd ansible && awk '/ansible_host/ {split($$2,h,"="); split($$3,u,"="); print u[2] "@" h[2]}' inventory.ini)

destroy:
	$(TG) destroy
