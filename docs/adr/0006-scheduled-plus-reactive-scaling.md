# ADR-0006: Scheduled + reactive scaling for scheduled peaks

**Context.** Variant traffic pattern: **scheduled-peaks** — tutoring sessions cluster on weekday evenings. A new agent
needs ~3–4 minutes to boot and join k3s, so purely reactive node scaling is late for a known rush.

**Decision.** Three layers:
1. **Scheduled ASG actions** (`Asia/Almaty`): 16:30 Mon–Fri min/desired 3 agents, 22:30 back to 2.
2. **Target tracking** on the ASG: average CPU 60 % (for unexpected load).
3. **HPA** on the Deployment: CPU 50 % (variant), 2–6 replicas, 120 s scale-down stabilisation.
Pods react in seconds; nodes are added ahead of time by the schedule, and by CPU if the peak is bigger than planned.

**Consequences.** Paying for one extra small node for 6 h on weekdays (~$2.5/month). Peak hours are an assumption to
check with real traffic. The CPU alarm (80 %) fires only if both scaling layers fall behind.
