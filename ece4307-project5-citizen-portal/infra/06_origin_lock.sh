#!/usr/bin/env bash
# Run only after https://app.<domain>/health works through Cloudflare.
. "$(dirname "$0")/lib.sh"; need ALBSG ALB_DNS APP_HOST
if [ -z "${PL:-}" ]; then
  curl -fsS https://www.cloudflare.com/ips-v4 | tr -d '\r' | grep -E '^[0-9./]+$' > "$TMP/ips"
  N=$(wc -l < "$TMP/ips"); [ "$N" -ge 10 ] || die "unexpected Cloudflare IP list ($N lines)"
  jq -Rn '[inputs|{Cidr:.,Description:"Cloudflare"}]' < "$TMP/ips" > "$TMP/entries.json"
  save PL "$(aws ec2 create-managed-prefix-list --prefix-list-name p5-cloudflare-v4 --address-family IPv4 --max-entries $N --entries "file://$TMP/entries.json" --query PrefixList.PrefixListId --output text)"
  until [ "$(aws ec2 describe-managed-prefix-lists --prefix-list-ids $PL --query 'PrefixLists[0].State' --output text)" = create-complete ]; do sleep 2; done
fi
RULES=$(aws ec2 describe-security-groups --group-ids $ALBSG --query 'SecurityGroups[0].IpPermissions' --output json)
echo "$RULES" | grep -q "$PL" || aws ec2 authorize-security-group-ingress --group-id $ALBSG --ip-permissions "IpProtocol=tcp,FromPort=443,ToPort=443,PrefixListIds=[{PrefixListId=$PL}]" >/dev/null
echo "$RULES" | grep -q '0.0.0.0/0' && aws ec2 revoke-security-group-ingress --group-id $ALBSG --protocol tcp --port 443 --cidr 0.0.0.0/0 >/dev/null
step "Load balancer inbound rule now"
aws ec2 describe-security-groups --group-ids $ALBSG --query 'SecurityGroups[0].IpPermissions[].{Port:FromPort,PrefixList:PrefixListIds[0].PrefixListId,OpenCidrs:length(IpRanges)}' --output table
sleep 8
step "Direct to the load balancer (must time out)"
curl -sk -m 8 -o /dev/null -w 'HTTP %{http_code}\n' "https://$ALB_DNS/health" || echo "curl exit code $? (28 = timed out: blocked by the security group)"
step "Through Cloudflare (must be 200)"
curl -s -m 15 -o /dev/null -w 'HTTP %{http_code}\n' "https://$APP_HOST/health" || true
shot 23 "prefix list rule, exit code 28, then HTTP 200"
