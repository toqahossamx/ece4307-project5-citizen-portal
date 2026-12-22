#!/usr/bin/env bash
# Read-only. Every line must say "none".
. "$(dirname "$0")/lib.sh"; set +eu
step "What is left of p5?"
c() { local n=$1 o; shift; o=$("$@" --output text 2>&1); [ "$o" = None ] && o=""; printf '%-18s %s\n' "$n" "${o:-none}"; }
c "Load balancers" aws elbv2 describe-load-balancers --query "LoadBalancers[?starts_with(LoadBalancerName,'p5-')].LoadBalancerName"
c "ECS clusters"    aws ecs list-clusters --query "clusterArns[?contains(@,'/p5-')]"
c "Databases"       aws rds describe-db-instances --query "DBInstances[?starts_with(DBInstanceIdentifier,'p5-')].DBInstanceIdentifier"
c "EC2 instances"   aws ec2 describe-instances --filters "Name=tag:Name,Values=p5-*" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'Reservations[].Instances[].InstanceId'
c "S3 buckets"      aws s3api list-buckets --query "Buckets[?starts_with(Name,'p5-')].Name"
c "ECR"             aws ecr describe-repositories --query "repositories[?starts_with(repositoryName,'p5-')].repositoryName"
c "Lambda"          aws lambda list-functions --query "Functions[?starts_with(FunctionName,'p5-')].FunctionName"
c "Security groups" aws ec2 describe-security-groups --query "SecurityGroups[?starts_with(GroupName,'p5-')].GroupName"
c "Secrets"         aws ssm get-parameters-by-path --path /p5 --query 'Parameters[].Name'
c "IAM users"       aws iam list-users --query "Users[?starts_with(UserName,'p5-') && ends_with(UserName,'-user')].UserName"
c "IAM roles"       aws iam list-roles --query "Roles[?starts_with(RoleName,'p5-')].RoleName"
shot 30 "every line says none"
