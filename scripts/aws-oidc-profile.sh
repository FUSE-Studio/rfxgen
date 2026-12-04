#!/usr/bin/env bash
# Write an AWS CLI profile backed by this Forgejo job's OIDC token, so a
# Makefile that runs `aws --profile <profile>` works unchanged in CI.
#
#   aws-oidc-profile.sh <profile> <account-id> <role-name>
#
# The job needs `enable-openid-connect: true`. The CLI re-reads the token file
# on every call and assumes the role itself (AssumeRoleWithWebIdentity), so
# nothing secret is stored on the forge and nothing long-lived is written.
set -euo pipefail

profile=${1:?profile}
account=${2:?account id}
role=${3:?role name}

: "${ACTIONS_ID_TOKEN_REQUEST_URL:?no OIDC token offered: set enable-openid-connect: true on the job}"

token_file=/tmp/oidc-token
python3 - > "$token_file" <<'PY'
import json, os, urllib.request
url = os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"]
url += ("&" if "?" in url else "?") + "audience=sts.amazonaws.com"
request = urllib.request.Request(url, headers={"Authorization": "bearer " + os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]})
print(json.load(urllib.request.urlopen(request))["value"])
PY
test -s "$token_file"

mkdir -p ~/.aws
umask 077
cat > ~/.aws/config <<EOF
[profile $profile]
role_arn = arn:aws:iam::$account:role/$role
web_identity_token_file = $token_file
role_session_name = forgejo-${GITHUB_RUN_ID:-local}
region = ${AWS_REGION:-us-east-2}
EOF

aws sts get-caller-identity --profile "$profile"
