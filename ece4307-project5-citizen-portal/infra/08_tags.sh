#!/usr/bin/env bash
# Course standard: every resource carries Project, Owner and Environment.
. "$(dirname "$0")/lib.sh"; need ACCOUNT_ID VPC ALB_ARN TG CERT SNS_ARN
OWNER=${OWNER:-p5-team}; A=$REGION:$ACCOUNT_ID
step "EC2 and network"
aws ec2 create-tags --resources $JUMP_IID $ALBSG $APPSG $JUMPSG $DBSG $PRIV1 $PRIV2 $PRIVRT ${PL:-} --tags Key=Project,Value=p5-citizen-portal Key=Owner,Value=$OWNER Key=Environment,Value=lab
step "Everything else"
aws resourcegroupstaggingapi tag-resources --tags Project=p5-citizen-portal,Owner=$OWNER,Environment=lab --query FailedResourcesMap --output json --resource-arn-list \
  $ALB_ARN $TG $CERT $SNS_ARN arn:aws:rds:$A:db:p5-citizen-db arn:aws:ecr:$A:repository/p5-citizen-portal arn:aws:s3:::$ASSET_BUCKET arn:aws:s3:::$WORM_BUCKET \
  arn:aws:ecs:$A:cluster/p5-cluster arn:aws:ecs:$A:service/p5-cluster/p5-citizen-svc arn:aws:lambda:$A:function:p5-alert-handler arn:aws:logs:$A:log-group:/ecs/p5-citizen-portal
aws resourcegroupstaggingapi get-resources --tag-filters Key=Project,Values=p5-citizen-portal --query 'ResourceTagMappingList[].ResourceARN' --output table
shot 29e "list of tagged resources"
