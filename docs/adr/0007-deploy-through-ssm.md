# ADR-0007: Deploy through SSM Run Command; no public Kubernetes API

**Context.** CI must deploy to a cluster in private subnets. Opening 6443 to GitHub's IP ranges or running a
self-hosted runner in the VPC would widen the attack surface or add cost.

**Decision.** CI uploads `k8s/` to `s3://…/deploy/<sha>/` and calls `ssm send-command` on the instance tagged
`Role=k3s-server`, which runs `tutoring-deploy <sha>`: render manifests, create Secrets from the 0400 files, apply,
`kubectl rollout status --timeout=300s`; on failure `kubectl rollout undo` and exit 1, so the CI job fails. Images are
immutable and tagged with the git SHA; `rollback.yml` redeploys any earlier SHA.

**Consequences.** No inbound port for deploys, every deploy is in SSM command history. Deploy needs `ssm:SendCommand`
limited to the server's tag (see the OIDC role policy).
