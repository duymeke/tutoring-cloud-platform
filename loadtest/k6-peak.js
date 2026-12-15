// Scheduled-peaks load test: a quiet afternoon, then the evening tutoring rush.
//   k6 run -e BASE_URL=https://<alb-dns> loadtest/k6-peak.js
// Watch the HPA (target 50 % CPU) add pods and the ASG add nodes; export the k6 summary
// and the Grafana / CloudWatch graphs for the report.
import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE = __ENV.BASE_URL;

export const options = {
  insecureSkipTLSVerify: true, // self-signed certificate on the load balancer (ADR-0005)
  scenarios: {
    evening_peak: {
      executor: 'ramping-vus',
      startVUs: 2,
      stages: [
        { duration: '2m', target: 5 },    // quiet
        { duration: '3m', target: 60 },   // tutoring sessions start
        { duration: '8m', target: 60 },   // peak
        { duration: '3m', target: 5 },    // after the rush
        { duration: '2m', target: 0 },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<1000'],
  },
};

export default function () {
  const list = http.get(`${BASE}/api/items?limit=20`, { tags: { name: 'list sessions' } });
  check(list, { 'list 200': (r) => r.status === 200 });

  if (Math.random() < 0.3) {
    const body = JSON.stringify({ title: `Session ${__VU}-${__ITER}`, description: 'Algebra, 60 min, room 204' });
    const created = http.post(`${BASE}/api/items`, body, {
      headers: { 'content-type': 'application/json' },
      tags: { name: 'book session' },
    });
    check(created, { 'create 201': (r) => r.status === 201 });
  }

  // CPU-heavy-ish endpoint so the HPA has something to react to
  http.post(`${BASE}/api/admin/check-password`, JSON.stringify({ password: 'Tutoring-Sessions-2026!' }), {
    headers: { 'content-type': 'application/json' },
    tags: { name: 'password check' },
  });
  sleep(0.2);
}
