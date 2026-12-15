# ADR-0004: Secrets in SSM Parameter Store; the Learner Lab IAM gap

**Context.** Secrets: four DB passwords, the app `SECRET_KEY` (48 chars), the k3s join token, the Grafana admin password.
AWS Academy Learner Lab blocks `iam:CreateRole`, so only the pre-made `LabRole` / `LabInstanceProfile` can be used, and
GitHub OIDC federation cannot be set up.

**Decision.**
- Terraform generates every secret (`random_password`, policy-compliant) into **SSM Parameter Store SecureString**
  (free tier; Secrets Manager would cost $0.40/secret/month). VMs read them at boot into **root-only 0400 files** under
  `/etc/tutoring/secrets`; the deploy step turns them into Kubernetes Secrets. User data contains no secrets.
- `use_lab_role = true` reuses `LabRole`. `use_lab_role = false` creates the **least-privilege roles written in
  `infra/modules/security`** (node, mysql, DLM, GitHub OIDC deploy role) — that is the policy we would use.
- CI: with `vars.AWS_ROLE_ARN` set, GitHub Actions assumes the OIDC role (no stored keys). In Learner Lab the
  temporary lab session credentials are stored as GitHub secrets and refreshed each lab session (they expire in hours).

**Gap.** `LabRole` is far broader than our policies (e.g. any SSM parameter, any S3 bucket). The report lists the
difference per role. Passwords also exist in the Terraform state, which is why the state bucket is encrypted, versioned,
private and TLS-only. Rotation of `app_rw` is scripted with MySQL dual passwords (`scripts/ops/rotate-app-rw.sh`).
