#!/usr/bin/env bash
. "$(dirname "$0")/lib.sh"; need ACCOUNT_ID GH_REPO TG
step "Trust GitHub Actions with OIDC (no access keys)"
PROVIDER=arn:aws:iam::$ACCOUNT_ID:oidc-provider/token.actions.githubusercontent.com
have aws iam get-open-id-connect-provider --open-id-connect-provider-arn $PROVIDER || {
  aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com >/dev/null; save OIDC_CREATED yes; }
# Repositories created after 15 July 2026 put numeric IDs in the token subject.
if [ -z "${GH_SUB:-}" ]; then
  curl -fsS "https://api.github.com/repos/$GH_REPO" > "$TMP/repo.json" || die "cannot read $GH_REPO from GitHub. Is it public and spelled correctly?"
  GH_SUB=$(jq -r '"repo:\(.owner.login)@\(.owner.id)/\(.name)@\(.id):ref:refs/heads/main"' "$TMP/repo.json")
fi
echo "Trusted subject: $GH_SUB"
cat > "$TMP/trust.json" <<J
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Federated":"$PROVIDER"},"Action":"sts:AssumeRoleWithWebIdentity",
 "Condition":{"StringEquals":{"token.actions.githubusercontent.com:aud":"sts.amazonaws.com","token.actions.githubusercontent.com:sub":"$GH_SUB"}}}]}
J
if have aws iam get-role --role-name p5-github-actions-role; then
  aws iam update-assume-role-policy --role-name p5-github-actions-role --policy-document "file://$TMP/trust.json"
else
  aws iam create-role --role-name p5-github-actions-role --assume-role-policy-document "file://$TMP/trust.json" >/dev/null
fi
aws iam put-role-policy --role-name p5-github-actions-role --policy-name deploy --policy-document "$(render "$HERE/iam-policies/github-role.json")"
shot 14 "trusted subject line"
echo "Add these two in GitHub > Settings > Secrets and variables > Actions > Variables:"
echo "  AWS_ROLE_ARN = arn:aws:iam::$ACCOUNT_ID:role/p5-github-actions-role"
echo "  TG_ARN       = $TG"
