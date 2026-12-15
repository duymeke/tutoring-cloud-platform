# Tutoring sessions — a production-style platform on AWS

CSS4005 Cloud Infrastructure Construction · Final project · **Dinmukhamed Suleim** (`ci-dinmukhamed-suleim-7398`)

A FastAPI app where every *item* is a tutoring session, deployed on a platform built from
scratch with Terraform: one VPC over two availability zones, **k3s on autoscaled VMs**, a
**self-hosted MySQL primary + replica**, S3, SSM Parameter Store, CloudWatch, and a GitHub
Actions pipeline that tests, scans, builds, pushes and deploys every commit.

```
Internet ──HTTPS 443──► ALB (public subnets, zone a + b, self-signed TLS)
                          │  target group: /readyz on every agent
                          ▼
            k3s agents (ASG, app subnets a + b) ── Traefik ── Ingress ── Service ── pods (HPA 50 %)
            k3s server (app subnet a, tainted)     ▲ deploy via SSM Run Command (API never exposed)
                          │ 3306 (SG chain node → db, NACL on db subnets)
                          ▼
            MySQL primary (db subnet a) ──GTID async──► MySQL replica (db subnet b)
            mysql.tutoring.internal (Route 53 private) → current primary
   S3: attachments (presigned URLs) · backups (14 d) · logs · deploy bundles   ECR: images by git SHA
   SSM Parameter Store: all secrets → 0400 files at boot      CloudWatch: dashboard, 6 alarms, logs
   One NAT instance for egress (ADR-0001)                     S3 gateway endpoint (free)
```

## Personal variant

| Parameter | Value | Where it is applied |
|---|---|---|
| Theme | Tutoring sessions | `APP_NAME`, items = sessions, k6 scenario |
| Resource prefix | `ci-dinmukhamed-suleim-7398` | every resource name and `Project` tag |
| VPC CIDR | `10.125.0.0/16` | `infra/modules/network` (6 subnets) |
| Traffic pattern | scheduled-peaks | scheduled ASG actions + target tracking + HPA |
| RPO / RTO | 4 h / 1 h | DLM snapshots every 4 h, dumps every 2 h, replica; restore drill |
| Monthly budget | $25 | AWS Budget alerts at 50 % / 100 %, cost choices in ADR-0001/0002 |
| Database | MySQL, self-hosted | `infra/modules/database`, `scripts/node/mysql.sh` |
| ClickHouse | no | not deployed (`CLICKHOUSE_URL` unset) |
| Cluster | k3s-on-autoscaled-vms | `infra/modules/cluster`, `scripts/node/k3s-*.sh` |
| HPA CPU target | 50 % | `k8s/app/hpa.yaml` |
| Password policy | min 16, symbol required | MySQL `validate_password`, app `/api/admin/check-password`, tests |
| Alarms | CPU > 80 %, 5xx > 10/min | `infra/modules/monitoring` |
| Backup retention | 14 days | S3 lifecycle, DLM retain rule, log retention, binlogs |

All variant values live in one file: [`infra/envs/prod/terraform.tfvars`](infra/envs/prod/terraform.tfvars) (no secrets).

## Repository layout

```
app/, tests/            the given FastAPI service (+ presigned S3 downloads, password-policy tests)
infra/bootstrap/        remote state: encrypted versioned S3 bucket + DynamoDB lock
infra/envs/prod/        root module, variant tfvars, outputs
infra/modules/          network · storage · security (SGs, IAM, secrets) · database · cluster · monitoring
scripts/node/           first-boot scripts the VMs pull from S3 (MySQL, k3s server/agent, backups, deploy)
scripts/ops/            operator scripts: deploy, probe, failover, restore, zone failure, role checks, rotation
k8s/                    namespaces, app (Deployment, Service, Ingress, HPA, PDB, NetworkPolicy), monitoring
loadtest/               k6 scenario for the evening peak
.github/workflows/      ci.yml (test → scan → build → push → deploy), rollback.yml
docs/                   ADRs, runbooks, evidence checklist
```

## Quick start (AWS Academy Learner Lab, us-east-1)

Full step-by-step guide with expected output: [docs/runbooks.md](docs/runbooks.md).

```bash
# 0. tools: terraform >= 1.6, aws cli v2 + session-manager-plugin, jq, docker, (k6 for the load test)
#    Learner Lab → AWS Details → copy the credentials into ~/.aws/credentials
# 1. remote state (once)
cd infra/bootstrap && terraform init && terraform apply
terraform output -raw backend_hcl > ../envs/prod/backend.hcl
# 2. platform (~10 min); edit owner + alert_email in terraform.tfvars first
cd ../envs/prod && terraform init -backend-config=backend.hcl && terraform apply
# 3. first release (CI does this on every push to main once the AWS secrets are set)
cd ../../.. && SHA=$(git rev-parse HEAD)
ECR=$(terraform -chdir=infra/envs/prod output -raw ecr_repository_url)
aws ecr get-login-password | docker login -u AWS --password-stdin "${ECR%%/*}"
docker build -t "$ECR:$SHA" . && docker push "$ECR:$SHA"
scripts/ops/deploy.sh "$SHA"
terraform -chdir=infra/envs/prod output app_url
```

Teardown: `terraform -chdir=infra/envs/prod destroy` (then `infra/bootstrap` after grading).

## Security at a glance

- Only the ALB accepts traffic from the internet (80 → 301, 443). Nodes accept only the ALB SG; MySQL only the node SG,
  plus a stateless NACL on the DB subnets. No SSH anywhere: the SSH daemon is disabled, access is SSM Session Manager.
- No access keys: instance roles only (`LabRole` in Learner Lab; least-privilege roles in `infra/modules/security` otherwise).
- Secrets are generated by Terraform into SSM SecureString, read at boot into `0400` root files, turned into Kubernetes
  Secrets at deploy time. Nothing secret in git, user data, images or tfvars.
- Encryption at rest everywhere (EBS, S3, DynamoDB, SNS); TLS 1.2/1.3 on the ALB; replication over TLS.
- CI: gitleaks on full history (fails), Trivy image scan (fails on CRITICAL), ECR scan on push, Trivy IaC + Checkov
  reports, kubeconform, shellcheck, password-policy tests.

## Decisions

[ADR index](docs/adr/README.md) — NAT instance, k3s on VMs, self-hosted MySQL, secrets & Learner Lab IAM gap,
self-signed TLS, scheduled scaling, deploy through SSM.

## Local development

The template's local setup still works: `cp .env.example .env && docker compose --profile mysql up --build`,
`make venv test lint`.

## Credits

Built on the CSS4005 course template (`weeebdev-edu/css4005-final-project`). k3s install script from get.k3s.io;
kube-state-metrics, Prometheus and Grafana upstream images. Written with help from an AI assistant (Claude);
every file is explained in the report and the ADRs.
