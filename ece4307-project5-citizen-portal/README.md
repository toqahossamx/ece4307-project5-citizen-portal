# ECE4307 Case Study 5: National Citizen Digital Identity & E-Services Portal

Course prototype. **Use mock data only.**

Cloudflare (WAF, DDoS, bots) -> AWS load balancer -> 2 Fargate containers -> private PostgreSQL. Certificates are signed with Ed25519 and chained in a SHA-256 ledger whose digests are locked in S3.

| Script (run in AWS CloudShell, in order) | What it does |
| --- | --- |
| `infra/01_bootstrap.sh` | account check, budget alert |
| `infra/02_iam.sh` | role groups, users, service roles |
| `infra/03_data.sh` | subnets, security groups, secrets, S3, RDS, jump server |
| `infra/evidence_iam.sh` | permit and deny table |
| `infra/04_app.sh` | certificate, image, load balancer, ECS |
| `infra/05_github.sh` | keyless deploy role for GitHub Actions |
| `infra/06_origin_lock.sh` | only Cloudflare can reach the load balancer |
| `infra/07_monitoring.sh` | alarms, e-mail, Lambda, dashboard |
| `infra/08_tags.sh` | Project, Owner and Environment tags |
| `infra/drill_failover.sh`, `infra/drill_rollback.sh`, `infra/attacks.sh` | drills |
| `infra/99_teardown.sh` | deletes everything, then proves it |

Output of every script is also saved in `~/evidence/`.

Run locally with Docker (optional):

```bash
export SIGNING_KEY_B64=$(openssl genpkey -algorithm ed25519 | base64 | tr -d '\n')
docker compose up -d --build    # http://localhost:8080
```

## Runbook

- **Deploy:** open a pull request, get the green check and one approval, merge. GitHub Actions does the rest.
- **Roll back:** a crashing version is rolled back by ECS. For a bad version that still runs: `git revert <commit>` through a pull request, or at once with `aws ecs update-service --cluster p5-cluster --service p5-citizen-svc --task-definition p5-citizen-task:<old revision>`.
- **Site is down:** 1) `aws logs tail /ecs/p5-citizen-portal --since 15m` 2) target health of `p5-tg` in the EC2 console 3) RDS status of `p5-citizen-db`. Cloudflare 521 or 522 means it cannot reach the load balancer, 526 means the origin certificate, plain-text 403 means the secret header.
- **Never** run destructive database changes in the same release as the code that needs them.
