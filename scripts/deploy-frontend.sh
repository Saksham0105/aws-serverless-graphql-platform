#!/usr/bin/env bash
# Publishes a built frontend. It is used for normal deploys and for rollbacks (deploying an
# older release). The target follows the hosting mode Terraform chose (SSM frontend_hosting):
#
# cloudfront: sync to the S3 origin with cache headers, then invalidate only index.html
#   assets/*   : content-hashed names, so they are cached for 1 year (immutable)
#   index.html : never cached, so users pick up a new release on the next load
#
# amplify: zip dist/ and publish it as a manual deployment to the Amplify branch.
#   Cache and security headers come from the app's custom headers (Terraform), and
#   Amplify invalidates its CDN cache on every deployment.
#
# usage: deploy-frontend.sh <dist-dir>
# needs: SSM_FRONTEND_HOSTING and either
#        SSM_FRONTEND_BUCKET + SSM_CLOUDFRONT_DISTRIBUTION_ID, or SSM_AMPLIFY_APP_ID + SSM_AMPLIFY_BRANCH
set -euo pipefail

DIST="${1:?dist dir required}"
HOSTING="${SSM_FRONTEND_HOSTING:-cloudfront}"

deploy_cloudfront() {
  local bucket="s3://${SSM_FRONTEND_BUCKET}"

  # Old hashed assets are kept on purpose: a browser still holding the previous
  # index.html can finish loading. Bucket versioning plus lifecycle cleans them up.
  aws s3 sync "$DIST" "$bucket" --exclude index.html \
    --cache-control "public, max-age=31536000, immutable"

  aws s3 cp "$DIST/index.html" "$bucket/index.html" \
    --cache-control "no-cache, no-store, must-revalidate" --content-type "text/html; charset=utf-8"

  local inv
  inv=$(aws cloudfront create-invalidation --distribution-id "$SSM_CLOUDFRONT_DISTRIBUTION_ID" \
    --paths "/index.html" "/" --query Invalidation.Id --output text)
  echo "Invalidation ${inv} created, waiting…"
  aws cloudfront wait invalidation-completed --distribution-id "$SSM_CLOUDFRONT_DISTRIBUTION_ID" --id "$inv"
}

deploy_amplify() {
  local app="$SSM_AMPLIFY_APP_ID" branch="$SSM_AMPLIFY_BRANCH"
  local zip
  zip="$(mktemp -d)/site.zip"
  (cd "$DIST" && zip -qr "$zip" .)

  # Only one job can run per branch: stop a leftover pending deployment (e.g. a cancelled run).
  local pending
  pending=$(aws amplify list-jobs --app-id "$app" --branch-name "$branch" --max-items 5 \
    --query "jobSummaries[?status=='PENDING'].jobId" --output text | tr -d '\r')
  for j in $pending; do
    [ "$j" = "None" ] && continue
    aws amplify stop-job --app-id "$app" --branch-name "$branch" --job-id "$j" >/dev/null || true
  done

  local out job url
  out=$(aws amplify create-deployment --app-id "$app" --branch-name "$branch" \
    --query '[jobId, zipUploadUrl]' --output text | tr -d '\r')
  job=$(cut -f1 <<<"$out")
  url=$(cut -f2 <<<"$out")

  curl --fail --silent --show-error -X PUT -H "Content-Type: application/zip" \
    --upload-file "$zip" "$url"
  aws amplify start-deployment --app-id "$app" --branch-name "$branch" --job-id "$job" >/dev/null
  echo "Amplify job ${job} started, waiting…"

  local status=""
  for _ in $(seq 1 60); do
    status=$(aws amplify get-job --app-id "$app" --branch-name "$branch" --job-id "$job" \
      --query job.summary.status --output text | tr -d '\r')
    case "$status" in
      SUCCEED) return 0 ;;
      FAILED | CANCELLED) echo "::error::Amplify deployment ${job} ended as ${status}" >&2; return 1 ;;
    esac
    sleep 5
  done
  echo "::error::Amplify deployment ${job} still ${status} after 5 minutes" >&2
  return 1
}

case "$HOSTING" in
  cloudfront) deploy_cloudfront ;;
  amplify) deploy_amplify ;;
  *) echo "unknown frontend hosting: ${HOSTING}" >&2; exit 1 ;;
esac
echo "Frontend published (${HOSTING})"
