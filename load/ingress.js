// One step of the load profile: GETs a payload from an origin gateway at a fixed arrival rate,
// playing the edge. Run by load/run-plan.sh on the load generator, which sets the environment read
// here. The server certificate is verified against whatever SSL_CERT_FILE names (the private CA).
import http from 'k6/http';
import { Counter, Rate, Trend } from 'k6/metrics';

const env = (name) => {
  if (!__ENV[name]) throw new Error(`${name} is not set`);
  return __ENV[name];
};

const hostname = env('TARGET_HOST');
const payload = env('PAYLOAD'); // 1kb or 100kb
const bytes = { '1kb': 1024, '100kb': 102400 }[payload];
const connection = env('CONNECTION'); // reused, or new: a full mTLS handshake for every request
const rate = Number(env('RATE'));
const seconds = Number(env('SECONDS_PER_STEP'));
const summaryFile = env('SUMMARY_FILE');
if (!bytes) throw new Error(`Unknown PAYLOAD ${payload}`);
if (connection !== 'reused' && connection !== 'new') throw new Error(`Unknown CONNECTION ${connection}`);

// Latency is the whole of what a request cost, including the wait for a connection and, for a new
// one, setting it up. k6's http_req_duration leaves that out. Only successful requests count, so
// that quick failures cannot make a step look fast.
const latency = new Trend('latency', true);
const handshake = new Trend('tls_handshake', true);
const succeeded = new Counter('succeeded');
const errors = new Rate('errors');

// A step is sustained when it passes all three.
const thresholds = {
  errors: [`rate<=${env('MAX_ERROR_RATE')}`],
  succeeded: [`count>=${Math.ceil(rate * seconds * Number(env('MIN_ACHIEVED')))}`],
  latency: [`p(99)<=${env('MAX_P99_MS')}`],
};

const clientCertificate = open(env('CLIENT_CERTIFICATE')); // certificate and key in one PEM file

export const options = {
  // The name goes out as SNI and Host and must be in the server certificate; it resolves here only.
  hosts: { [hostname]: env('TARGET_ADDRESS') },
  tlsAuth: [{ cert: clientCertificate, key: clientCertificate }],
  noConnectionReuse: connection === 'new',
  scenarios: {
    step: {
      executor: 'constant-arrival-rate',
      rate,
      timeUnit: '1s',
      duration: `${seconds}s`,
      preAllocatedVUs: Math.min(Math.max(Math.ceil(rate / 2), 20), 1000),
      maxVUs: Math.min(Math.max(rate * 2, 100), 2000),
      gracefulStop: '10s',
    },
  },
  summaryTrendStats: ['avg', 'p(50)', 'p(95)', 'p(99)', 'max'],
  thresholds,
};

let reported = false;

export default function () {
  const response = http.get(`https://${hostname}/payload/${payload}`, {
    responseType: 'binary',
    redirects: 0,
    timeout: '10s',
  });
  const ok = response.status === 200 && response.body !== null && response.body.byteLength === bytes;
  errors.add(!ok);
  if (ok) {
    succeeded.add(1);
    // For a new connection, blocked covers connecting and the TLS handshake.
    latency.add(response.timings.blocked + response.timings.duration);
    if (connection === 'new') handshake.add(response.timings.tls_handshaking);
  } else if (!reported && __VU <= 3) {
    reported = true;
    const size = response.body ? response.body.byteLength : 0;
    console.warn(`failed: status ${response.status}, ${size} bytes, ${response.error || 'no transport error'}`);
  }
}

export function handleSummary(data) {
  const value = (metric, name) => (data.metrics[metric] ? data.metrics[metric].values[name] : undefined);
  return {
    [summaryFile]: JSON.stringify(data, null, 2),
    stdout:
      `succeeded ${value('succeeded', 'count') || 0}, error rate ${value('errors', 'rate')}, ` +
      `latency p50 ${value('latency', 'p(50)')} ms, p99 ${value('latency', 'p(99)')} ms, ` +
      `dropped ${value('dropped_iterations', 'count') || 0}\n`,
  };
}
