#!/usr/bin/env bash
# One-time setup by an account admin (account 755729228426): lets the "Backend deploy (SAM)"
# GitHub Actions workflow assume an AWS role through OIDC, so no AWS keys are stored in GitHub.
#
#   AWS_PROFILE=<admin profile> bash infra/github/create-deploy-role.sh
#
# Only pushes / manual runs on main of cs361-teamproject/Room_Reservation_361 can assume the role.
# Safe to re-run: existing provider and role are kept, the role's policy is overwritten.
set -euo pipefail
cd "$(dirname "$0")"

ACCOUNT=755729228426
ROLE=roomres-github-deploy
PROVIDER_ARN=arn:aws:iam::$ACCOUNT:oidc-provider/token.actions.githubusercontent.com

if ! aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$PROVIDER_ARN" >/dev/null 2>&1; then
  aws iam create-open-id-connect-provider \
    --url https://token.actions.githubusercontent.com \
    --client-id-list sts.amazonaws.com >/dev/null
  echo "created OIDC provider"
fi

if ! aws iam get-role --role-name "$ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$ROLE" \
    --description "GitHub Actions: SAM deploy of roomres-backend-dev" \
    --assume-role-policy-document file://deploy-role-trust.json >/dev/null
  echo "created role $ROLE"
else
  aws iam update-assume-role-policy --role-name "$ROLE" --policy-document file://deploy-role-trust.json
fi

aws iam put-role-policy --role-name "$ROLE" --policy-name sam-deploy \
  --policy-document file://deploy-role-policy.json
echo "role ready: arn:aws:iam::$ACCOUNT:role/$ROLE"
