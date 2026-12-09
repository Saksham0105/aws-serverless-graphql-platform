#!/usr/bin/env bash
# Publishes a built frontend to the S3 origin with correct cache headers and invalidates
# only what changes. It is used for normal deploys and for rollbacks (deploying an older release).
#
#   assets/* : content-hashed names, so they are cached for 1 year (immutable)
#   index.html : never cached, so users pick up a new release on the next load
#
# usage: deploy-frontend.sh <dist-dir>
# needs: SSM_FRONTEND_BUCKET SSM_CLOUDFRONT_DISTRIBUTION_ID
set -euo pipefail

DIST="${1:?dist dir required}"
BUCKET="s3://${SSM_FRONTEND_BUCKET}"

# Old hashed assets are kept on purpose: a browser still holding the previous
# index.html can finish loading. Bucket versioning plus lifecycle cleans them up.
aws s3 sync "$DIST" "$BUCKET" --exclude index.html \
  --cache-control "public, max-age=31536000, immutable"

aws s3 cp "$DIST/index.html" "$BUCKET/index.html" \
  --cache-control "no-cache, no-store, must-revalidate" --content-type "text/html; charset=utf-8"

inv=$(aws cloudfront create-invalidation --distribution-id "$SSM_CLOUDFRONT_DISTRIBUTION_ID" \
  --paths "/index.html" "/" --query Invalidation.Id --output text)
echo "Invalidation ${inv} created, waiting…"
aws cloudfront wait invalidation-completed --distribution-id "$SSM_CLOUDFRONT_DISTRIBUTION_ID" --id "$inv"
echo "Frontend published"
