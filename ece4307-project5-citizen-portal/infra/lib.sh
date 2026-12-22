# Shared by every script: strict mode, saved IDs, and a log of all output in ~/evidence.
set -euo pipefail
export P=p5 REGION=us-east-1 AWS_DEFAULT_REGION=us-east-1 AWS_REGION=us-east-1 AWS_PAGER=""
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(dirname "$HERE")"
ENV_FILE="$HOME/p5.env"; touch "$ENV_FILE"; . "$ENV_FILE"
mkdir -p "$HOME/evidence"
exec > >(tee -a "$HOME/evidence/$(basename "$0" .sh).log") 2>&1
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# save NAME VALUE: remember a NON-SECRET id for the next script. Secrets go to SSM only.
save() { sed -i "/^export $1=/d" "$ENV_FILE"; printf 'export %s=%q\n' "$1" "$2" >> "$ENV_FILE"; export "$1=$2"; }
step() { printf '\n=== %s\n' "$*"; }
shot() { printf '\n>>> SCREENSHOT %s: %s\n' "$1" "$2"; }
die()  { printf 'STOP: %s\n' "$*"; exit 1; }
need() { local v; for v in "$@"; do [ -n "${!v:-}" ] || die "$v is not set. Run the earlier scripts first."; done; }
have() { "$@" >/dev/null 2>&1; }
put_secret() { have aws ssm get-parameter --name "/p5/$1" || aws ssm put-parameter --name "/p5/$1" --type SecureString --value "$2" >/dev/null; echo "SSM SecureString /p5/$1 ready"; }
# render FILE: fill the placeholders of a policy template
render() { sed -e "s/__ACCOUNT__/$ACCOUNT_ID/g" -e "s/__REGION__/$REGION/g" "$1" > "$TMP/policy.json"; echo "file://$TMP/policy.json"; }
