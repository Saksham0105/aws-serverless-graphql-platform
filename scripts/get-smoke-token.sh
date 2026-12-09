#!/usr/bin/env bash
# Prints a short-lived (15 min) Cognito access token for the dedicated smoke-test user.
#
# The credentials are read from Secrets Manager at run time: they are never stored in
# GitHub and never printed. The deploy role may read only this one secret and may call
# AdminInitiateAuth only on this user pool. The CI app client allows no other auth flow.
#
# usage: token=$(get-smoke-token.sh); echo "::add-mask::$token"
# needs: SSM_SMOKE_USER_SECRET_ARN SSM_COGNITO_USER_POOL_ID SSM_COGNITO_CI_CLIENT_ID
set -euo pipefail

creds=$(aws secretsmanager get-secret-value --secret-id "$SSM_SMOKE_USER_SECRET_ARN" \
  --query SecretString --output text)
username=$(jq -r .username <<<"$creds")
password=$(jq -r .password <<<"$creds")
unset creds

aws cognito-idp admin-initiate-auth \
  --user-pool-id "$SSM_COGNITO_USER_POOL_ID" \
  --client-id "$SSM_COGNITO_CI_CLIENT_ID" \
  --auth-flow ADMIN_USER_PASSWORD_AUTH \
  --auth-parameters "USERNAME=${username},PASSWORD=${password}" \
  --query AuthenticationResult.AccessToken --output text
