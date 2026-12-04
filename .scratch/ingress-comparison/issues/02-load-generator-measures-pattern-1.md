# 02: Load generator measures pattern 1

**What to build:** One script creates the load generator, gets it admitted to pattern 1's origin gateway, runs a smoke or full test against a new lightweight endpoint, and saves the raw results with a summary. Teardown removes it. See the spec beside this ticket and ADR 0002.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

Needs billable Azure resources: check vCPU quota and remaining credit, show the estimate and get the user's go-ahead first. Tear down afterwards.

- [ ] container-service serves 1 KB and 100 KB responses from a dedicated endpoint, covered by local path tests
- [ ] k6 runs on a temporary Linux VM with a static public IP, in its own VNet in Australia East, presenting the edge client certificate and verifying the server certificate against the private CA
- [ ] The origin gateway admits the edge stand-in and the load generator's single address, and nothing else; a redeploy does not leave a stale allowance
- [ ] The full profile covers a warm-up, 50, 200 and 500 requests per second, a ramp to saturation, reused connections and a new handshake per request, both payload sizes, and three runs with the median reported
- [ ] The summary reports p50, p95, p99, maximum sustained rate, limiting component and error rate, and records the capacity settings of the run
- [ ] Smoke mode fails on any error response or failure to connect
- [ ] The verify script still passes for pattern 1, and teardown removes everything the load generator created
