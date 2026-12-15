#!/bin/bash
# User's-eye view during drills: every 0.5 s GET /readyz, every 2 s POST a session.
# Writes a CSV and, on Ctrl-C, prints failed requests and the longest outage.
#   scripts/ops/probe.sh [https://alb-dns] > /dev/null   (CSV in probe-<time>.csv)
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
URL=${1:-}
if [ -z "$URL" ]; then
  # shellcheck source=SCRIPTDIR/lib.sh
  . scripts/ops/lib.sh
  URL="https://$(alb_dns)"
fi
OUT="probe-$(date +%Y%m%d-%H%M%S).csv"
echo "time,kind,status,ms" >"$OUT"
echo "probing $URL -> $OUT (Ctrl-C to stop)" >&2

summary() {
  echo >&2
  awk -F, 'NR > 1 {
      total++; ok = ($3 ~ /^2/);
      if (!ok) { fail++; if (start == "") start = $1; last = $1 }
      else if (start != "") { print "outage " start " -> " last > "/dev/stderr"; start = "" }
    }
    END { printf "requests %d, failed %d (%.2f%%)\n", total, fail, 100 * fail / (total ? total : 1) > "/dev/stderr" }' "$OUT"
  exit 0
}
trap summary INT TERM

n=0
while true; do
  now=$(date +%H:%M:%S.%3N)
  r=$(curl -sk -o /dev/null -m 3 -w '%{http_code},%{time_total}' "$URL/readyz" || echo "000,3")
  echo "$now,ready,${r%%,*},$(awk -v t="${r##*,}" 'BEGIN{printf "%d", t*1000}')" >>"$OUT"
  if [ $((n % 4)) -eq 0 ]; then
    r=$(curl -sk -o /dev/null -m 3 -w '%{http_code},%{time_total}' -H 'content-type: application/json' \
      -d "{\"title\":\"probe $now\",\"description\":\"drill write\"}" "$URL/api/items" || echo "000,3")
    echo "$now,write,${r%%,*},$(awk -v t="${r##*,}" 'BEGIN{printf "%d", t*1000}')" >>"$OUT"
  fi
  n=$((n + 1))
  sleep 0.5
done
