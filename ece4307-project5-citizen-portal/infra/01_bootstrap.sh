#!/usr/bin/env bash
# Usage: EMAIL=you@example.com GH_REPO=owner/ece4307-project5-citizen-portal bash infra/01_bootstrap.sh
. "$(dirname "$0")/lib.sh"
: "${EMAIL:?set EMAIL=...}" "${GH_REPO:?set GH_REPO=owner/repo}"
step "Who am I?"
aws sts get-caller-identity --output table
ARN=$(aws sts get-caller-identity --query Arn --output text)
case "$ARN" in *:root) die "you are signed in as root. Create an IAM admin user, sign in with it, then run this again.";; esac
save ACCOUNT_ID "$(aws sts get-caller-identity --query Account --output text)"
save EMAIL "$EMAIL"; save GH_REPO "$GH_REPO"
save DOMAIN "${DOMAIN:-ahmedkamelcloud.live}"; save APP_HOST "app.$DOMAIN"
save ASSET_BUCKET "p5-citizen-assets-$ACCOUNT_ID"; save WORM_BUCKET "p5-ledger-worm-$ACCOUNT_ID"
have aws iam list-roles --max-items 1 || die "this account cannot manage IAM. Ask Eng. Seif which account to use."
[ "$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'length(Vpcs)' --output text)" = 1 ] || die "no default VPC in us-east-1. Run: aws ec2 create-default-vpc"

step "Budget: \$5 a month, e-mail at 50% and 100%"
cat > "$TMP/budget.json" <<J
{"BudgetName":"p5-lab-credit-guard","BudgetLimit":{"Amount":"5","Unit":"USD"},"TimeUnit":"MONTHLY","BudgetType":"COST"}
J
cat > "$TMP/notify.json" <<J
[{"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":50,"ThresholdType":"PERCENTAGE"},"Subscribers":[{"SubscriptionType":"EMAIL","Address":"$EMAIL"}]},
 {"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":100,"ThresholdType":"PERCENTAGE"},"Subscribers":[{"SubscriptionType":"EMAIL","Address":"$EMAIL"}]}]
J
have aws budgets describe-budget --account-id "$ACCOUNT_ID" --budget-name p5-lab-credit-guard || \
  aws budgets create-budget --account-id "$ACCOUNT_ID" --budget "file://$TMP/budget.json" --notifications-with-subscribers "file://$TMP/notify.json"
aws budgets describe-budget --account-id "$ACCOUNT_ID" --budget-name p5-lab-credit-guard \
  --query 'Budget.{Name:BudgetName,Limit:BudgetLimit.Amount,Unit:BudgetLimit.Unit,Period:TimeUnit}' --output table
shot 01 "identity table and budget table"
