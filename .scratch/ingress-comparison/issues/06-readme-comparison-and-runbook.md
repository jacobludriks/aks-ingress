# 06: README comparison and runbook

**What to build:** A reader of the README can understand the three ingress patterns, compare them and decide which to use, and a colleague can repeat the work from the runbook. See the spec beside this ticket.

**Blocked by:** 05 (Clean-room deployment and measured comparison)

**Status:** ready-for-agent

- [ ] Each pattern has its data flow, with every hop's transport security shown
- [ ] Pros and cons per pattern, including each hop without mutual TLS and the operational effort
- [ ] One table of measured results, matching the saved summary
- [ ] Estimated monthly list prices in AUD per pattern, for PoC and production-grade sizing, dated and marked as estimates, with sources
- [ ] A "when to choose which" recommendation covering latency, throughput, security, cost and operational effort
- [ ] Limits of the figures stated: no edge or internet latency, `GET` only, per APIM unit ceiling, PoC sizing, APIM policy overhead unmeasured
- [ ] The existing pattern 1 content is kept, including the change that was uncommitted when the spec was written
- [ ] The runbook covers deploying, verifying, load testing, teardown and troubleshooting for all patterns
