# ADR-0005: Self-signed certificate on the ALB

**Context.** HTTPS is required. ACM public certificates need a domain we control and DNS validation; Learner Lab has no
registered domain.

**Decision.** Terraform creates a key and a self-signed certificate (`tls` provider, 90 days) and imports it into ACM.
The ALB listens on 443 with `ELBSecurityPolicy-TLS13-1-2-2021-06`; port 80 redirects to 443.

**Consequences.** Traffic is encrypted, but browsers show a warning and clients need `-k` / `insecureSkipTLSVerify`.
With a domain: an ACM certificate with DNS validation, swapped in by changing `certificate_arn`.
