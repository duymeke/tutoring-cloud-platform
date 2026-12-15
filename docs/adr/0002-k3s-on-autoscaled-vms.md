# ADR-0002: k3s on autoscaled VMs with a single server

**Context.** The variant requires `k3s-on-autoscaled-vms`. EKS would add $0.10/h (~$73/month) for the control plane,
three times the budget. Learner Lab also restricts the IAM that EKS needs.

**Decision.** One k3s **server** (control plane, tainted `NoSchedule`) at a fixed IP in app subnet a; **agents** in an
Auto Scaling group over both app subnets (min 2, max 4). Agents join with a token from SSM, label themselves with
`topology.kubernetes.io/zone`, and the Deployment spreads pods across zones (`maxSkew: 1`, `DoNotSchedule`).
The ALB targets the agents on port 80, where k3s' built-in Traefik serves the Ingress. k3s ships metrics-server, so the
HPA works without extra components. A cron job on the server deletes Node objects of terminated agents.

**Consequences.** The control plane is a single point of failure for *changes* (deploys, scaling pods); running pods keep
serving if the server dies, and the server is recreated by Terraform and redeploys the last release from
`s3://…/deploy/current` on boot. An HA control plane (3 servers with embedded etcd) would triple control-plane cost.
