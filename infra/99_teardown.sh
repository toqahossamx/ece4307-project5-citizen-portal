#!/usr/bin/env bash
# Deletes everything this project created in AWS. Safe to run again if a step is still busy.
. "$(dirname "$0")/lib.sh"; need ACCOUNT_ID
set +eu
read -r -p "This permanently deletes all p5 resources in account $ACCOUNT_ID, including the database. Type DELETE: " a
[ "$a" = DELETE ] || { echo "Nothing deleted."; exit 1; }
del() { echo "- $*" | cut -c1-110; "$@" >/dev/null 2>"$TMP/err" || echo "    $(tail -1 "$TMP/err" | cut -c1-160)"; }
retry() { echo "- $*" | cut -c1-110; for i in $(seq 1 20); do "$@" >/dev/null 2>"$TMP/err" && return; grep -qE 'NotFound|does not exist|NoSuch' "$TMP/err" && return; sleep 15; done; echo "    STILL THERE: $(tail -1 "$TMP/err")"; }

step "Compute and load balancer"
del aws ecs update-service --cluster p5-cluster --service p5-citizen-svc --desired-count 0
del aws ecs delete-service --cluster p5-cluster --service p5-citizen-svc --force
[ -n "$LISTENER" ] && del aws elbv2 delete-listener --listener-arn $LISTENER
[ -n "$ALB_ARN" ] && { del aws elbv2 delete-load-balancer --load-balancer-arn $ALB_ARN; aws elbv2 wait load-balancers-deleted --load-balancer-arns $ALB_ARN; }
[ -n "$TG" ] && retry aws elbv2 delete-target-group --target-group-arn $TG
[ -n "$JUMP_IID" ] && del aws ec2 terminate-instances --instance-ids $JUMP_IID
del aws rds delete-db-instance --db-instance-identifier p5-citizen-db --skip-final-snapshot --delete-automated-backups
aws ecs wait services-inactive --cluster p5-cluster --services p5-citizen-svc
retry aws ecs delete-cluster --cluster p5-cluster
for d in $(aws ecs list-task-definitions --family-prefix p5-citizen-task --query 'taskDefinitionArns[]' --output text); do del aws ecs deregister-task-definition --task-definition $d; done

step "Monitoring"
del aws cloudwatch delete-alarms --alarm-names p5-5xx-alarm p5-unhealthy-alarm p5-integrity-alarm
del aws cloudwatch delete-dashboards --dashboard-names p5-portal
del aws lambda delete-function --function-name p5-alert-handler
[ -n "$SNS_ARN" ] && del aws sns delete-topic --topic-arn $SNS_ARN
del aws logs delete-log-group --log-group-name /ecs/p5-citizen-portal
del aws logs delete-log-group --log-group-name /aws/lambda/p5-alert-handler

step "Storage (Governance lock is bypassed on purpose)"
for b in "$ASSET_BUCKET" "$WORM_BUCKET"; do
  have aws s3api head-bucket --bucket "$b" || continue
  while :; do
    aws s3api list-object-versions --bucket "$b" --max-items 500 --output json | jq '{Objects:([.Versions[]?,.DeleteMarkers[]?]|map({Key,VersionId})),Quiet:true}' > "$TMP/v.json"
    [ "$(jq '.Objects|length' "$TMP/v.json")" -gt 0 ] 2>/dev/null || break
    B=""; [ "$b" = "$WORM_BUCKET" ] && B=--bypass-governance-retention
    aws s3api delete-objects --bucket "$b" --delete "file://$TMP/v.json" $B > "$TMP/out" 2>&1 || { cat "$TMP/out"; break; }
    grep -q '"Errors"' "$TMP/out" && { cat "$TMP/out"; break; }
  done
  del aws s3api delete-bucket --bucket "$b"
done
del aws ecr delete-repository --repository-name p5-citizen-portal --force

step "Waiting for the database and jump server to disappear (about 5 minutes)"
[ -n "$JUMP_IID" ] && aws ec2 wait instance-terminated --instance-ids $JUMP_IID
aws rds wait db-instance-deleted --db-instance-identifier p5-citizen-db

step "Network"
del aws rds delete-db-subnet-group --db-subnet-group-name p5-db-subnets
for g in $DBSG $APPSG $JUMPSG $ALBSG; do retry aws ec2 delete-security-group --group-id $g; done
[ -n "$PL" ] && retry aws ec2 delete-managed-prefix-list --prefix-list-id $PL
for s in $PRIV1 $PRIV2; do retry aws ec2 delete-subnet --subnet-id $s; done
[ -n "$PRIVRT" ] && del aws ec2 delete-route-table --route-table-id $PRIVRT
[ -n "$CERT" ] && retry aws acm delete-certificate --certificate-arn $CERT

step "Identity, secrets, budget"
for r in frontend backend dba secops; do u=p5-$r-user g=p5-$r-group
  for k in $(aws iam list-access-keys --user-name $u --query 'AccessKeyMetadata[].AccessKeyId' --output text 2>/dev/null); do del aws iam delete-access-key --user-name $u --access-key-id $k; done
  for m in $(aws iam list-mfa-devices --user-name $u --query 'MFADevices[].SerialNumber' --output text 2>/dev/null); do del aws iam deactivate-mfa-device --user-name $u --serial-number $m; del aws iam delete-virtual-mfa-device --serial-number $m; done
  have aws iam get-login-profile --user-name $u && del aws iam delete-login-profile --user-name $u
  del aws iam remove-user-from-group --user-name $u --group-name $g
  del aws iam delete-user --user-name $u
  del aws iam delete-group-policy --group-name $g --policy-name p5-$r-policy
  del aws iam detach-group-policy --group-name $g --policy-arn arn:aws:iam::aws:policy/IAMUserChangePassword
  del aws iam delete-group --group-name $g
done
del aws iam remove-role-from-instance-profile --instance-profile-name p5-jump-profile --role-name p5-jump-role
del aws iam delete-instance-profile --instance-profile-name p5-jump-profile
for r in p5-ecs-exec-role p5-ecs-task-role p5-jump-role p5-lambda-role p5-github-actions-role; do
  have aws iam get-role --role-name $r || continue
  for a in $(aws iam list-attached-role-policies --role-name $r --query 'AttachedPolicies[].PolicyArn' --output text); do del aws iam detach-role-policy --role-name $r --policy-arn $a; done
  for n in $(aws iam list-role-policies --role-name $r --query 'PolicyNames[]' --output text); do del aws iam delete-role-policy --role-name $r --policy-name $n; done
  del aws iam delete-role --role-name $r
done
[ "$OIDC_CREATED" = yes ] && del aws iam delete-open-id-connect-provider --open-id-connect-provider-arn arn:aws:iam::$ACCOUNT_ID:oidc-provider/token.actions.githubusercontent.com
del aws ssm delete-parameters --names /p5/db_pass /p5/db_host /p5/signing_key_b64 /p5/kiosk_key /p5/origin_secret
del aws budgets delete-budget --account-id $ACCOUNT_ID --budget-name p5-lab-credit-guard
bash "$HERE/98_verify_clean.sh"
