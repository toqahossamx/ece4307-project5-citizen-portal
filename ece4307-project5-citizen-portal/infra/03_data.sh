#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"; need ACCOUNT_ID ASSET_BUCKET WORM_BUCKET
step "Network: 2 public subnets (default VPC) + 2 new private subnets with no internet route"
save VPC "$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)"
pub() { aws ec2 describe-subnets --filters Name=vpc-id,Values=$VPC Name=default-for-az,Values=true Name=availability-zone,Values=$1 --query 'Subnets[0].SubnetId' --output text; }
save S1 "$(pub us-east-1a)"; save S2 "$(pub us-east-1b)"
priv() { # priv VAR CIDR AZ
  [ -n "${!1:-}" ] && return
  save "$1" "$(aws ec2 create-subnet --vpc-id $VPC --cidr-block "$2" --availability-zone "$3" --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=p5-private-$3}]" --query Subnet.SubnetId --output text)"
}
priv PRIV1 172.31.200.0/24 us-east-1a; priv PRIV2 172.31.201.0/24 us-east-1b
if [ -z "${PRIVRT:-}" ]; then
  save PRIVRT "$(aws ec2 create-route-table --vpc-id $VPC --tag-specifications 'ResourceType=route-table,Tags=[{Key=Name,Value=p5-private-rt}]' --query RouteTable.RouteTableId --output text)"
  for s in $PRIV1 $PRIV2; do aws ec2 associate-route-table --route-table-id $PRIVRT --subnet-id $s >/dev/null; done
fi

step "Security groups, each one only trusts the group in front of it"
sg() { [ -n "${!1:-}" ] || save "$1" "$(aws ec2 create-security-group --group-name "$2" --description "$3" --vpc-id $VPC --query GroupId --output text)"; }
sg ALBSG p5-alb-sg "P5 ALB"; sg APPSG p5-app-sg "P5 ECS app"; sg JUMPSG p5-jump-sg "P5 SSM jump server"; sg DBSG p5-db-sg "P5 private RDS"
allow() { aws ec2 authorize-security-group-ingress "$@" >/dev/null 2>"$TMP/err" || grep -q Duplicate "$TMP/err" || { cat "$TMP/err"; exit 1; }; }
# 443 is open to the world only until 06_origin_lock.sh narrows it to Cloudflare
[ -n "${PL:-}" ] || allow --group-id $ALBSG --protocol tcp --port 443 --cidr 0.0.0.0/0
allow --group-id $APPSG --protocol tcp --port 8080 --source-group $ALBSG
allow --group-id $DBSG --protocol tcp --port 5432 --source-group $APPSG
allow --group-id $DBSG --protocol tcp --port 5432 --source-group $JUMPSG

step "Secrets, generated here and kept only in SSM Parameter Store"
put_secret db_pass "$(openssl rand -hex 16)"
put_secret signing_key_b64 "$(openssl genpkey -algorithm ed25519 | base64 | tr -d '\n')"
put_secret kiosk_key "$(openssl rand -hex 24)"
put_secret origin_secret "$(openssl rand -hex 24)"

step "S3 (assets + WORM ledger) and ECR"
have aws s3api head-bucket --bucket $ASSET_BUCKET || aws s3api create-bucket --bucket $ASSET_BUCKET >/dev/null
have aws s3api head-bucket --bucket $WORM_BUCKET || aws s3api create-bucket --bucket $WORM_BUCKET --object-lock-enabled-for-bucket >/dev/null
aws s3api put-object-lock-configuration --bucket $WORM_BUCKET --object-lock-configuration '{"ObjectLockEnabled":"Enabled","Rule":{"DefaultRetention":{"Mode":"GOVERNANCE","Days":1}}}' >/dev/null
aws s3 cp "$HERE/assets/logo.svg" s3://$ASSET_BUCKET/assets/logo.svg --content-type image/svg+xml
have aws ecr describe-repositories --repository-names p5-citizen-portal || aws ecr create-repository --repository-name p5-citizen-portal --image-scanning-configuration scanOnPush=true >/dev/null

step "Private PostgreSQL (takes 5 to 10 minutes)"
have aws rds describe-db-subnet-groups --db-subnet-group-name p5-db-subnets || \
  aws rds create-db-subnet-group --db-subnet-group-name p5-db-subnets --db-subnet-group-description "P5 private subnets" --subnet-ids $PRIV1 $PRIV2 >/dev/null
have aws rds describe-db-instances --db-instance-identifier p5-citizen-db || \
  aws rds create-db-instance --db-instance-identifier p5-citizen-db --db-instance-class db.t3.micro --engine postgres \
    --master-username citizenadmin --master-user-password "$(aws ssm get-parameter --name /p5/db_pass --with-decryption --query Parameter.Value --output text)" \
    --allocated-storage 20 --storage-type gp3 --storage-encrypted --vpc-security-group-ids $DBSG --db-subnet-group-name p5-db-subnets \
    --no-publicly-accessible --db-name citizen_portal --backup-retention-period 1 >/dev/null

step "Jump server: no inbound ports, reached only through SSM Session Manager"
if [ -z "${JUMP_IID:-}" ]; then
  cat > "$TMP/user-data.sh" <<'U'
#!/bin/bash
for v in 17 16 15; do dnf install -y postgresql$v && break; done
cat > /usr/local/bin/p5-psql <<'S'
#!/bin/bash
# Opens psql on the private database. The password comes from SSM and is never shown.
export AWS_DEFAULT_REGION=us-east-1
get() { aws ssm get-parameter --name "/p5/$1" --with-decryption --query Parameter.Value --output text; }
PGHOST=$(get db_host) PGPASSWORD=$(get db_pass) PGUSER=citizenadmin PGDATABASE=citizen_portal PGSSLMODE=require exec psql "$@"
S
chmod 755 /usr/local/bin/p5-psql
U
  AMI=$(aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query Parameter.Value --output text)
  for try in 1 2 3 4 5 6; do   # a new instance profile needs a few seconds to become visible
    IID=$(aws ec2 run-instances --image-id $AMI --instance-type t3.micro --subnet-id $S1 --security-group-ids $JUMPSG \
      --associate-public-ip-address --iam-instance-profile Name=p5-jump-profile --metadata-options HttpTokens=required \
      --user-data "file://$TMP/user-data.sh" --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=p5-jump}]' \
      --query 'Instances[0].InstanceId' --output text 2>"$TMP/err") && break
    [ $try = 6 ] && { cat "$TMP/err"; exit 1; }; sleep 10
  done
  save JUMP_IID "$IID"
fi

step "Waiting for the database"
aws rds wait db-instance-available --db-instance-identifier p5-citizen-db
save RDS_ENDPOINT "$(aws rds describe-db-instances --db-instance-identifier p5-citizen-db --query 'DBInstances[0].Endpoint.Address' --output text)"
aws ssm put-parameter --name /p5/db_host --type String --value "$RDS_ENDPOINT" --overwrite >/dev/null
aws rds describe-db-instances --db-instance-identifier p5-citizen-db --query 'DBInstances[0].{Status:DBInstanceStatus,Public:PubliclyAccessible,Encrypted:StorageEncrypted,Class:DBInstanceClass}' --output table
aws ec2 describe-security-groups --group-ids $ALBSG $APPSG $DBSG $JUMPSG --query "SecurityGroups[].{Name:GroupName,Id:GroupId,Port:IpPermissions[0].FromPort,AllowedGroups:join(',',IpPermissions[].UserIdGroupPairs[].GroupId),AllowedCidr:join(',',IpPermissions[].IpRanges[].CidrIp)}" --output table
shot 04 "database table (Public = False) and security group table"

step "Can CloudShell reach the database directly? It must not."
if timeout 6 bash -c "</dev/tcp/$RDS_ENDPOINT/5432" 2>/dev/null; then echo "REACHABLE: something is wrong"; else echo "BLOCKED: no direct route to $RDS_ENDPOINT:5432"; fi
shot 05 "BLOCKED line"
