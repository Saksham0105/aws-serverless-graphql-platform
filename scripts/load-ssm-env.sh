#!/usr/bin/env bash
# Exports every /<project>/<stage>/* SSM parameter as SSM_<NAME> into the GitHub Actions
# environment. Terraform publishes these values, so the pipeline never hardcodes
# bucket names, ARNs or IDs, and GitHub needs no copies of them.
set -euo pipefail

prefix="/${PROJECT:-bitcot}/${STAGE:-prod}/"
out="${GITHUB_ENV:-/dev/stdout}"

aws ssm get-parameters-by-path --path "$prefix" \
  --query 'Parameters[].[Name,Value]' --output text |
while IFS=$'\t' read -r name value; do
  key="SSM_$(basename "$name" | tr '[:lower:]' '[:upper:]')"
  echo "${key}=${value}" >> "$out"
  echo "loaded ${key}"
done
