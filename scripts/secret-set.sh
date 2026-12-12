#!/usr/bin/env bash
# Usage: secret-set.sh SECRET_ID PROJECT_ID < value
# Adds stdin as the secret's newest version, then destroys the older ones: the
# free tier covers 6 active versions, and a replaced value is useless anyway.
# The value only ever travels through pipes (not argv, history or files).
set -euo pipefail

secret=${1:?secret id}
project=${2:?project id}

new=$(gcloud secrets versions add "$secret" --project="$project" --data-file=- --format='value(name)')
new=${new##*/}
echo "Added $secret version $new"

gcloud secrets versions list "$secret" --project="$project" \
  --filter='state=ENABLED OR state=DISABLED' --format='value(name)' |
  while read -r v; do
    v=${v##*/}
    [ "$v" = "$new" ] && continue
    gcloud secrets versions destroy "$v" --secret="$secret" --project="$project" --quiet --verbosity=error
    echo "Destroyed $secret version $v"
  done
