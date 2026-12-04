# 06: README comparison and runbook

**What to build:** A reader of the README can understand the three ingress patterns, compare them and decide which to use, and a colleague can repeat the work from the runbook. See the spec beside this ticket.

**Blocked by:** 05 (Clean-room deployment and measured comparison)

**Status:** resolved

- [x] Each pattern has its data flow, with every hop's transport security shown
- [x] Pros and cons per pattern, including each hop without mutual TLS and the operational effort
- [x] One table of measured results, matching the saved summary
- [x] Estimated monthly list prices in AUD per pattern, for PoC and production-grade sizing, dated and marked as estimates, with sources
- [x] A "when to choose which" recommendation covering latency, throughput, security, cost and operational effort
- [x] Limits of the figures stated: no edge or internet latency, `GET` only, per APIM unit ceiling, PoC sizing, APIM policy overhead unmeasured
- [x] The existing pattern 1 content is kept, including the change that was uncommitted when the spec was written
- [x] The runbook covers deploying, verifying, load testing, teardown and troubleshooting for all patterns

## Comments

### 2026-12-04: README and runbook written

Documentation only: no code, script or template changed, so no tests were added or run. Nothing in
Azure was created, changed or queried.

- The README table of measured results was compared cell by cell with
  `load-results/20261204-053846-full/summary.json` (48 cells, no difference).
- Prices are list prices in AUD from the Azure Retail Prices API, as retrieved on 2026-12-04 during
  design. The monthly figures are arithmetic on them (730 hours), not compared with a bill. The
  production-grade sizing is an assumption made for this ticket, not designed or tested.
- The Istio support date and the billing of Application Gateway's minimum instances were read again in
  Microsoft's documentation on 2026-12-04.
- Not substantiated, and said so in the README or runbook: bandwidth or egress billing of the test
  traffic; what AGC bills for capacity units when idle; the node OS disk size; the availability of
  either API Management arrangement in the production-grade estimate; the troubleshooting rows for
  patterns 2 and 3 and load testing, most of which follow from the configuration rather than from
  symptoms seen.
- The runbook's commands were not run again.
- `origin/main` has a screenshot section in the README (commit 5f5b649, with `docs/images/`) that is
  not in `integration/ingress-comparison`. It was not brought over; merging the two will need it
  placed by hand.
