# 05: Clean-room deployment and measured comparison

**What to build:** From an empty resource group, one deploy run produces all three patterns, one verify run proves them, the full load profile measures each in turn, and teardown leaves nothing behind. The results are kept in the repository for the README. See the spec beside this ticket.

**Blocked by:** 02 (Load generator measures pattern 1), 04 (Pattern 3 works in Azure)

**Status:** ready-for-agent

Needs billable Azure resources: check vCPU quota and remaining credit, show the estimate and get the user's go-ahead first. Tear down afterwards.

- [ ] Teardown, then deployment from nothing with no manual steps beyond login and confirmation
- [ ] One verify run passes every check for all three patterns
- [ ] The load generator is admitted at every origin gateway and nothing else new is
- [ ] container-service and ingress gateway replicas are fixed and shown not to be the bottleneck, or the report says where they were
- [ ] The full profile runs against each pattern, one at a time, with identical settings
- [ ] The summary is checked once against the raw k6 output
- [ ] Raw results, summary and capacity settings are saved, containing no keys or certificates
- [ ] Teardown completes and a check afterwards shows nothing billable or soft-deleted left that would block redeployment
