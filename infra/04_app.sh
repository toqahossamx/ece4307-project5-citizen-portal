#!/usr/bin/env bash
# Needs ~/origin.pem and ~/origin.key (Cloudflare Origin CA certificate).
. "$(dirname "$0")/lib.sh"; need ACCOUNT_ID S1 S2 ALBSG APPSG VPC RDS_ENDPOINT APP_HOST
REPO=$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com/p5-citizen-portal
step "Certificate"
if [ -z "${CERT:-}" ]; then
  [ -s ~/origin.pem ] && [ -s ~/origin.key ] || die "save the Cloudflare Origin certificate as ~/origin.pem and its key as ~/origin.key"
  openssl x509 -in ~/origin.pem -noout -subject -enddate
  [ "$(openssl x509 -in ~/origin.pem -noout -pubkey)" = "$(openssl pkey -in ~/origin.key -pubout)" ] || die "the certificate and key do not match"
  save CERT "$(aws acm import-certificate --certificate fileb://$HOME/origin.pem --private-key fileb://$HOME/origin.key --query CertificateArn --output text)"
  rm -f ~/origin.key; echo "Imported into ACM. The private key file was deleted from CloudShell."
fi
step "First image (later ones come from GitHub Actions)"
aws ecr get-login-password | docker login --username AWS --password-stdin "${REPO%%/*}"
docker build -t $REPO:latest "$ROOT/app"
docker push $REPO:latest

step "Load balancer: 403 by default, forwards only with the secret header"
[ -n "${TG:-}" ] || save TG "$(aws elbv2 create-target-group --name p5-tg --protocol HTTP --port 8080 --target-type ip --vpc-id $VPC --health-check-path /health --health-check-interval-seconds 15 --healthy-threshold-count 2 --query 'TargetGroups[0].TargetGroupArn' --output text)"
aws elbv2 modify-target-group-attributes --target-group-arn $TG --attributes Key=deregistration_delay.timeout_seconds,Value=20 >/dev/null
[ -n "${ALB_ARN:-}" ] || save ALB_ARN "$(aws elbv2 create-load-balancer --name p5-alb --subnets $S1 $S2 --security-groups $ALBSG --query 'LoadBalancers[0].LoadBalancerArn' --output text)"
save ALB_DNS "$(aws elbv2 describe-load-balancers --load-balancer-arns $ALB_ARN --query 'LoadBalancers[0].DNSName' --output text)"
[ -n "${LISTENER:-}" ] || save LISTENER "$(aws elbv2 create-listener --load-balancer-arn $ALB_ARN --protocol HTTPS --port 443 --certificates CertificateArn=$CERT \
  --ssl-policy ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09 \
  --default-actions 'Type=fixed-response,FixedResponseConfig={StatusCode=403,ContentType=text/plain,MessageBody=Forbidden}' --query 'Listeners[0].ListenerArn' --output text)"
if [ -z "${RULE:-}" ]; then
  SECRET=$(aws ssm get-parameter --name /p5/origin_secret --with-decryption --query Parameter.Value --output text)
  printf '[{"Field":"http-header","HttpHeaderConfig":{"HttpHeaderName":"X-Origin-Secret","Values":["%s"]}}]' "$SECRET" > "$TMP/cond.json"
  save RULE "$(aws elbv2 create-rule --listener-arn $LISTENER --priority 1 --conditions "file://$TMP/cond.json" --actions Type=forward,TargetGroupArn=$TG --query 'Rules[0].RuleArn' --output text)"
fi

step "ECS Fargate: 2 containers in 2 availability zones"
have aws logs create-log-group --log-group-name /ecs/p5-citizen-portal || true
aws logs put-retention-policy --log-group-name /ecs/p5-citizen-portal --retention-in-days 7
aws ecs create-cluster --cluster-name p5-cluster >/dev/null
SSM=arn:aws:ssm:$REGION:$ACCOUNT_ID:parameter/p5
cat > "$TMP/task.json" <<J
{"family":"p5-citizen-task","networkMode":"awsvpc","requiresCompatibilities":["FARGATE"],"cpu":"256","memory":"512","runtimePlatform":{"operatingSystemFamily":"LINUX","cpuArchitecture":"X86_64"},
 "executionRoleArn":"arn:aws:iam::$ACCOUNT_ID:role/p5-ecs-exec-role","taskRoleArn":"arn:aws:iam::$ACCOUNT_ID:role/p5-ecs-task-role",
 "containerDefinitions":[{"name":"portal","image":"$REPO:latest","essential":true,"portMappings":[{"containerPort":8080}],
  "healthCheck":{"command":["CMD","python","-c","import urllib.request; urllib.request.urlopen('http://localhost:8080/health', timeout=4)"],"interval":30,"timeout":5,"retries":3,"startPeriod":60},
  "environment":[{"name":"DB_HOST","value":"$RDS_ENDPOINT"},{"name":"DB_USER","value":"citizenadmin"},{"name":"DB_NAME","value":"citizen_portal"},
   {"name":"ASSET_BUCKET","value":"$ASSET_BUCKET"},{"name":"WORM_BUCKET","value":"$WORM_BUCKET"},{"name":"PUBLIC_URL","value":"https://$APP_HOST"},{"name":"AWS_DEFAULT_REGION","value":"$REGION"}],
  "secrets":[{"name":"DB_PASS","valueFrom":"$SSM/db_pass"},{"name":"SIGNING_KEY_B64","valueFrom":"$SSM/signing_key_b64"},{"name":"KIOSK_KEY","valueFrom":"$SSM/kiosk_key"}],
  "logConfiguration":{"logDriver":"awslogs","options":{"awslogs-group":"/ecs/p5-citizen-portal","awslogs-region":"$REGION","awslogs-stream-prefix":"portal"}}}]}
J
aws ecs register-task-definition --cli-input-json "file://$TMP/task.json" >/dev/null
if [ "$(aws ecs describe-services --cluster p5-cluster --services p5-citizen-svc --query 'services[0].status' --output text)" = ACTIVE ]; then
  aws ecs update-service --cluster p5-cluster --service p5-citizen-svc --task-definition p5-citizen-task --desired-count 2 --force-new-deployment >/dev/null
else
  aws ecs create-service --cluster p5-cluster --service-name p5-citizen-svc --task-definition p5-citizen-task --desired-count 2 --launch-type FARGATE \
    --network-configuration "awsvpcConfiguration={subnets=[$S1,$S2],securityGroups=[$APPSG],assignPublicIp=ENABLED}" \
    --load-balancers "targetGroupArn=$TG,containerName=portal,containerPort=8080" --health-check-grace-period-seconds 60 \
    --deployment-configuration 'deploymentCircuitBreaker={enable=true,rollback=true},minimumHealthyPercent=100,maximumPercent=200' >/dev/null
fi
echo "waiting for both containers to pass health checks..."
aws ecs wait services-stable --cluster p5-cluster --services p5-citizen-svc
aws ecs describe-services --cluster p5-cluster --services p5-citizen-svc --query 'services[0].{Service:serviceName,Desired:desiredCount,Running:runningCount,Status:status}' --output table
aws elbv2 describe-target-health --target-group-arn $TG --query 'TargetHealthDescriptions[].{IP:Target.Id,Zone:Target.AvailabilityZone,Health:TargetHealth.State}' --output table
shot 07 "service table and two healthy targets"
step "Direct request to the load balancer, without the secret header"
curl -sk -o /dev/null -w 'HTTP %{http_code}\n' "https://$ALB_DNS/health"
shot 08 "HTTP 403: the origin refuses anyone who skips Cloudflare"
echo; echo "Next, in Cloudflare: CNAME  app  ->  $ALB_DNS  (proxied)"
