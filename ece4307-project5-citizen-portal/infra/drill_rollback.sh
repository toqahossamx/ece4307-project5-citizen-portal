#!/usr/bin/env bash
# Deploys a version that crashes on purpose. ECS must reject it and go back by itself, with no downtime.
. "$(dirname "$0")/lib.sh"; need APP_HOST
S="--cluster p5-cluster --services p5-citizen-svc"
good=$(aws ecs describe-services $S --query 'services[0].taskDefinition' --output text)
step "Good version now: ${good##*/}"
aws ecs describe-task-definition --task-definition "$good" --query taskDefinition --output json \
 | jq '{family,networkMode,requiresCompatibilities,cpu,memory,executionRoleArn,taskRoleArn,runtimePlatform,containerDefinitions}
       | .containerDefinitions[0].command=["python","-c","raise SystemExit(\"broken on purpose\")"]' > "$TMP/bad.json"
bad=$(aws ecs register-task-definition --cli-input-json "file://$TMP/bad.json" --query taskDefinition.taskDefinitionArn --output text)
step "Deploying broken version: ${bad##*/}"
aws ecs update-service --cluster p5-cluster --service p5-citizen-svc --task-definition "$bad" >/dev/null
for i in $(seq 1 60); do
  read -r now state < <(aws ecs describe-services $S --query 'services[0].[taskDefinition,deployments[0].rolloutState]' --output text)
  printf '%s  service uses %-22s %-12s site: HTTP %s\n' "$(date +%T)" "${now##*/}" "$state" "$(curl -s -m 5 -o /dev/null -w '%{http_code}' "https://$APP_HOST/health" || true)"
  [ "$now" = "$good" ] && [ "$state" = COMPLETED ] && break
  sleep 15
done
aws ecs describe-services $S --query 'services[0].events[0:6].[createdAt,message]' --output table
aws ecs deregister-task-definition --task-definition "$bad" >/dev/null
[ "$now" = "$good" ] && echo "ROLLED BACK to ${good##*/}" || die "not rolled back yet. Run: aws ecs update-service --cluster p5-cluster --service p5-citizen-svc --task-definition ${good##*/}"
shot 24b "site stays at HTTP 200 and the ROLLED BACK line"
