#!/usr/bin/env bash
# Proves permit and deny with real calls. Temporary keys are created, used and deleted here.
. "$(dirname "$0")/lib.sh"; need ACCOUNT_ID ASSET_BUCKET
USERS="frontend backend dba secops"; declare -A KID SEC
cleanup() { for r in "${!KID[@]}"; do aws iam delete-access-key --user-name p5-$r-user --access-key-id "${KID[$r]}" && echo "temporary key of p5-$r-user deleted"; done; rm -rf "$TMP"; }
trap cleanup EXIT
for r in $USERS; do
  read -r k s < <(aws iam create-access-key --user-name p5-$r-user --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text); KID[$r]=$k; SEC[$r]=$s
done
echo "waiting 20 seconds for the temporary keys to work..."; sleep 20
try() { # try ROLE EXPECTED command...
  local r=$1 want=$2 got; shift 2
  if env -u AWS_SESSION_TOKEN -u AWS_PROFILE AWS_ACCESS_KEY_ID="${KID[$r]}" AWS_SECRET_ACCESS_KEY="${SEC[$r]}" "$@" >/dev/null 2>"$TMP/err"; then got=PERMITTED
  elif grep -qE 'AccessDenied|UnauthorizedOperation|not authorized' "$TMP/err"; then got=DENIED; else got="ERROR $(tail -1 "$TMP/err")"; fi
  printf '%-9s %-42s %-10s %s\n' "$r" "$(echo "${*:2:3}" | cut -c1-42)" "$got" "$([ "$got" = "$want" ] && echo as-expected || echo "UNEXPECTED, wanted $want")"
}
printf '\n%-9s %-42s %-10s %s\n' ROLE COMMAND RESULT CHECK
try frontend PERMITTED aws s3 ls s3://$ASSET_BUCKET
try frontend DENIED    aws rds describe-db-instances
try frontend DENIED    aws ecs list-tasks --cluster p5-cluster
try backend  PERMITTED aws ecr list-images --repository-name p5-citizen-portal
try backend  DENIED    aws rds describe-db-instances
try backend  DENIED    aws s3 ls s3://$ASSET_BUCKET
try dba      PERMITTED aws rds describe-db-instances
try dba      DENIED    aws s3 ls s3://$ASSET_BUCKET
try dba      DENIED    aws ecr list-images --repository-name p5-citizen-portal
try secops   PERMITTED aws ec2 describe-security-groups
try secops   DENIED    aws ec2 create-security-group --group-name x --description x
try secops   DENIED    aws rds describe-db-instances
shot 03 "the whole table"
