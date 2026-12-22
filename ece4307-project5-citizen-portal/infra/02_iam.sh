#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"; need ACCOUNT_ID
step "Four role groups, four users, one scoped policy each"
for ROLE in frontend backend dba secops; do
  have aws iam get-group --group-name $P-$ROLE-group || aws iam create-group --group-name $P-$ROLE-group >/dev/null
  have aws iam get-user --user-name $P-$ROLE-user || aws iam create-user --user-name $P-$ROLE-user >/dev/null
  aws iam add-user-to-group --user-name $P-$ROLE-user --group-name $P-$ROLE-group
  aws iam put-group-policy --group-name $P-$ROLE-group --policy-name $P-$ROLE-policy --policy-document "$(render "$HERE/iam-policies/$ROLE.json")"
  aws iam attach-group-policy --group-name $P-$ROLE-group --policy-arn arn:aws:iam::aws:policy/IAMUserChangePassword
  echo "$P-$ROLE-user -> $P-$ROLE-group -> $P-$ROLE-policy"
done

role() { # role NAME SERVICE
  printf '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"%s"},"Action":"sts:AssumeRole"}]}' "$2" > "$TMP/trust.json"
  have aws iam get-role --role-name "$1" || aws iam create-role --role-name "$1" --assume-role-policy-document "file://$TMP/trust.json" >/dev/null
}
step "Service roles (no access keys anywhere)"
role $P-ecs-exec-role ecs-tasks.amazonaws.com
aws iam attach-role-policy --role-name $P-ecs-exec-role --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
aws iam put-role-policy --role-name $P-ecs-exec-role --policy-name secrets --policy-document "$(render "$HERE/iam-policies/execution-role.json")"
role $P-ecs-task-role ecs-tasks.amazonaws.com
aws iam put-role-policy --role-name $P-ecs-task-role --policy-name app --policy-document "$(render "$HERE/iam-policies/task-role.json")"
role $P-jump-role ec2.amazonaws.com
aws iam attach-role-policy --role-name $P-jump-role --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
aws iam put-role-policy --role-name $P-jump-role --policy-name dblogin --policy-document "$(render "$HERE/iam-policies/jump-role.json")"
have aws iam get-instance-profile --instance-profile-name $P-jump-profile || {
  aws iam create-instance-profile --instance-profile-name $P-jump-profile >/dev/null
  aws iam add-role-to-instance-profile --instance-profile-name $P-jump-profile --role-name $P-jump-role; }
role $P-lambda-role lambda.amazonaws.com
aws iam attach-role-policy --role-name $P-lambda-role --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
aws iam put-role-policy --role-name $P-lambda-role --policy-name incidents --policy-document "$(render "$HERE/iam-policies/lambda-role.json")"
have aws iam get-role --role-name AWSServiceRoleForECS || aws iam create-service-linked-role --aws-service-name ecs.amazonaws.com >/dev/null

step "Result"
aws iam list-users  --query "Users[?starts_with(UserName,'p5-')].UserName" --output table
aws iam list-groups --query "Groups[?starts_with(GroupName,'p5-')].GroupName" --output table
aws iam list-roles  --query "Roles[?starts_with(RoleName,'p5-')].RoleName" --output table
shot 02 "users, groups and roles tables"
