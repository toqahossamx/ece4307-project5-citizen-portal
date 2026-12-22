#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"; need APP_HOST
URL=https://$APP_HOST
step "Two containers answer in turn"
for i in $(seq 1 12); do curl -s "$URL/whoami" | jq -r .container_hostname; done | sort | uniq -c
step "Stop one container, then call /health every second for 90 seconds"
TASK=$(aws ecs list-tasks --cluster p5-cluster --service-name p5-citizen-svc --query 'taskArns[0]' --output text)
aws ecs stop-task --cluster p5-cluster --task "$TASK" --reason "Failover drill" --query 'task.{Task:taskArn,Desired:desiredStatus}' --output table
for i in $(seq 1 90); do
  printf '%s %s\n' "$(date +%T)" "$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$URL/health" || true)"; sleep 1
done > "$TMP/health"
awk '{print $2}' "$TMP/health" | sort | uniq -c | sed 's/$/  <- count, HTTP status/'
aws ecs wait services-stable --cluster p5-cluster --services p5-citizen-svc
step "ECS replaced the stopped container by itself"
aws ecs describe-services --cluster p5-cluster --services p5-citizen-svc --query 'services[0].events[0:5].[createdAt,message]' --output table
aws ecs describe-services --cluster p5-cluster --services p5-citizen-svc --query 'services[0].{Desired:desiredCount,Running:runningCount}' --output table
shot 24 "status counts, events and Running = 2"
