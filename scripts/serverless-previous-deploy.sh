#!/usr/bin/env bash
# Prints the timestamp of the latest Serverless deployment stored in the artifacts bucket
# (i.e. the version that is live *before* a new deploy). `serverless rollback --timestamp`
# uses it to restore that exact package and CloudFormation template.
#
# usage: serverless-previous-deploy.sh <service> <stage>
# needs: SSM_ARTIFACTS_BUCKET
set -euo pipefail

SERVICE="${1:?service}"
STAGE="${2:?stage}"

aws s3api list-objects-v2 --bucket "$SSM_ARTIFACTS_BUCKET" \
  --prefix "serverless/${SERVICE}/${STAGE}/" --delimiter / \
  --query 'CommonPrefixes[].Prefix' --output text |
  tr '\t' '\n' | sed -nE 's#.*/([0-9]{13})-[^/]*/$#\1#p' | sort -n | tail -1
