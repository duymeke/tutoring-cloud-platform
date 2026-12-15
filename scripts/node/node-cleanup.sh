#!/bin/bash
# Delete Node objects whose VM is gone (NotReady/Unknown for more than 10 minutes),
# so terminated Auto Scaling instances don't linger in `kubectl get nodes`.
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
now=$(date +%s)
kubectl get nodes -o json | jq -r '
  .items[]
  | select(.spec.taints == null or (.spec.taints | map(.key) | index("node-role.kubernetes.io/control-plane") | not))
  | {name: .metadata.name, c: (.status.conditions[] | select(.type == "Ready"))}
  | select(.c.status != "True")
  | "\(.name) \(.c.lastHeartbeatTime)"' |
  while read -r name hb; do
    age=$((now - $(date -d "$hb" +%s)))
    if [ "$age" -gt 600 ]; then
      echo "[$(date -Is)] deleting stale node $name (no heartbeat for ${age}s)"
      kubectl delete node "$name" --wait=false
    fi
  done
