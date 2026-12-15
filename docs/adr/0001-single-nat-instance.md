# ADR-0001: One NAT instance instead of NAT gateways

**Context.** Private app and DB subnets need outbound internet (packages, k3s install, ECR, SSM, CloudWatch).
The variant budget is **$25/month**. A NAT gateway costs about $0.045/h (~$33/month) before data charges; one per
zone doubles that. That alone is more than the whole budget.

**Options.** (a) NAT gateway per zone — HA, ~$66+/month. (b) One NAT gateway — ~$33/month, zone-a dependency.
(c) One NAT instance (t3.nano, iptables MASQUERADE) — a few dollars a month, zone-a dependency, we patch it.

**Decision.** (c): one `t3.nano` NAT instance in public subnet a, `source_dest_check = false`, one private route table
for both zones. Plus a free **S3 gateway endpoint**, so backups, bootstrap scripts and image layers don't touch the NAT.

**Consequences.** If zone a or the NAT instance fails, private hosts lose *outbound* internet. Serving traffic is not
affected (ALB → nodes → MySQL stays inside the VPC), but new nodes cannot bootstrap and ECR pulls fail until the NAT is
back. Recovery: `terraform apply` recreates it in minutes. In production with a real budget: NAT gateway per zone.
