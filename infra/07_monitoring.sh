#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"; need ACCOUNT_ID ALB_ARN TG EMAIL ASSET_BUCKET
step "SNS topic with e-mail"
save SNS_ARN "$(aws sns create-topic --name p5-ops-alerts --query TopicArn --output text)"
aws sns list-subscriptions-by-topic --topic-arn $SNS_ARN --output text | grep -qF "$EMAIL" || aws sns subscribe --topic-arn $SNS_ARN --protocol email --notification-endpoint "$EMAIL" >/dev/null

step "Lambda alert handler"
(cd "$HERE" && python3 -c "import sys,zipfile; zipfile.ZipFile(sys.argv[1],'w').write('lambda_alert.py')" "$TMP/fn.zip")
if have aws lambda get-function --function-name p5-alert-handler; then
  aws lambda update-function-code --function-name p5-alert-handler --zip-file "fileb://$TMP/fn.zip" >/dev/null
else
  aws lambda create-function --function-name p5-alert-handler --runtime python3.13 --handler lambda_alert.handler --timeout 15 \
    --role arn:aws:iam::$ACCOUNT_ID:role/p5-lambda-role --environment "Variables={ASSET_BUCKET=$ASSET_BUCKET}" --zip-file "fileb://$TMP/fn.zip" >/dev/null
  aws lambda wait function-active-v2 --function-name p5-alert-handler
fi
FN=arn:aws:lambda:$REGION:$ACCOUNT_ID:function:p5-alert-handler
have aws lambda add-permission --function-name p5-alert-handler --statement-id sns --action lambda:InvokeFunction --principal sns.amazonaws.com --source-arn $SNS_ARN || true
aws sns subscribe --topic-arn $SNS_ARN --protocol lambda --notification-endpoint $FN >/dev/null

step "Alarms: 5XX errors, unhealthy containers, ledger tampering"
LB=${ALB_ARN#*loadbalancer/}; TGD=${TG##*:}
alarm() { aws cloudwatch put-metric-alarm --evaluation-periods 1 --period 60 --threshold 1 --comparison-operator GreaterThanOrEqualToThreshold --treat-missing-data notBreaching --alarm-actions $SNS_ARN "$@"; }
alarm --alarm-name p5-5xx-alarm --namespace AWS/ApplicationELB --metric-name HTTPCode_Target_5XX_Count --statistic Sum --dimensions Name=LoadBalancer,Value=$LB
alarm --alarm-name p5-unhealthy-alarm --namespace AWS/ApplicationELB --metric-name UnHealthyHostCount --statistic Maximum --dimensions Name=LoadBalancer,Value=$LB Name=TargetGroup,Value=$TGD
aws logs put-metric-filter --log-group-name /ecs/p5-citizen-portal --filter-name p5-integrity-breach --filter-pattern '"INTEGRITY_BREACH"' \
  --metric-transformations metricName=IntegrityBreach,metricNamespace=P5,metricValue=1
alarm --alarm-name p5-integrity-alarm --namespace P5 --metric-name IntegrityBreach --statistic Sum

step "Dashboard"
cat > "$TMP/dash.json" <<J
{"widgets":[
 {"type":"metric","x":0,"y":0,"width":12,"height":6,"properties":{"region":"$REGION","title":"Requests and responses","stat":"Sum","period":60,"metrics":[["AWS/ApplicationELB","RequestCount","LoadBalancer","$LB"],[".","HTTPCode_Target_2XX_Count",".","."],[".","HTTPCode_Target_4XX_Count",".","."],[".","HTTPCode_Target_5XX_Count",".","."]]}},
 {"type":"metric","x":12,"y":0,"width":12,"height":6,"properties":{"region":"$REGION","title":"Healthy containers","stat":"Minimum","period":60,"metrics":[["AWS/ApplicationELB","HealthyHostCount","TargetGroup","$TGD","LoadBalancer","$LB"]]}},
 {"type":"metric","x":0,"y":6,"width":12,"height":6,"properties":{"region":"$REGION","title":"ECS CPU and memory %","stat":"Average","period":60,"metrics":[["AWS/ECS","CPUUtilization","ServiceName","p5-citizen-svc","ClusterName","p5-cluster"],[".","MemoryUtilization",".",".",".","."]]}},
 {"type":"metric","x":12,"y":6,"width":12,"height":6,"properties":{"region":"$REGION","title":"Ledger tampering detected","stat":"Sum","period":60,"metrics":[["P5","IntegrityBreach"]]}}]}
J
aws cloudwatch put-dashboard --dashboard-name p5-portal --dashboard-body "file://$TMP/dash.json" >/dev/null
aws cloudwatch describe-alarms --alarm-name-prefix p5- --query 'MetricAlarms[].{Alarm:AlarmName,State:StateValue}' --output table
echo "Now open the e-mail from AWS Notifications and press Confirm subscription."
