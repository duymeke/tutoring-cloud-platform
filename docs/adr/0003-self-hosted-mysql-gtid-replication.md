# ADR-0003: Self-hosted MySQL with a GTID async replica and DNS-based failover

**Context.** The assignment forbids RDS. Variant: MySQL, RPO 4 h, RTO 1 h, backups kept 14 days.

**Decision.**
- MySQL 8 (Ubuntu package) on two VMs: **primary in db subnet a, replica in db subnet b**, data on a separate encrypted
  gp3 EBS volume each. GTID-based async replication over TLS (`SOURCE_SSL=1`, `SOURCE_AUTO_POSITION=1`).
- The app connects to **`mysql.tutoring.internal`** (Route 53 private zone, TTL 10 s). Failover = fence the old primary,
  promote the replica (`STOP REPLICA; RESET REPLICA ALL; read_only=OFF`), UPSERT the record, restart pods
  (`scripts/ops/db-failover.sh`). Manual, measured, no split brain from an automatic tool.
- Backups: DLM EBS snapshots every 4 h kept 14 days; `mysqldump` to S3 every 2 h (only on the writable host),
  expired by S3 lifecycle after 14 days; binlogs kept 14 days.
- Roles: `admin` (all on `tutoring.*`, no global admin), `app_rw` (DML + CREATE/ALTER/INDEX because the given app creates
  its table on startup), `app_ro` (SELECT), `repl` (replication only). Accounts are limited to the app or DB subnets
  (`'user'@'10.125.11.0/255.255.255.0'`). `validate_password`: length 16, mixed case, number, special character.

**RDS / Aurora comparison.** RDS Multi-AZ gives automatic failover (~60–120 s), point-in-time restore to the second,
managed patching and backups — at ~$25–30/month for the smallest Multi-AZ instance, i.e. the whole budget. Self-hosting
costs two t3.small VMs, but we own patching, failover, backups and monitoring (all scripted here), and failover is
manual. RPO with async replication is "seconds of lag" for a replica failover and "up to 2 h" for a dump restore.

**Consequences.** After a failover the old primary must be rebuilt as a replica (runbook). The DDL grant on `app_rw`
is a known least-privilege gap; with migrations run by `admin` it would be removed.
