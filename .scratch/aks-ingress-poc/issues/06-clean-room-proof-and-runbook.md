# 06: Clean-room proof and runbook

**What to build:** A colleague can follow the runbook to deploy the PoC from an empty resource group with one script, prove every done criterion in one verify run, tear it all down, and deploy it again.

**Blocked by:** 05 (external-service on App Service reaches AGC, and only it can)

**Status:** ready-for-agent

- [ ] One deploy run from an empty resource group produces a working path with no manual steps beyond login and confirmation
- [ ] One verify run reports pass for every done criterion in the spec
- [ ] Teardown removes everything, including role assignments and soft-deleted leftovers that would block redeployment
- [ ] A redeploy after teardown succeeds and passes verify
- [ ] The runbook covers prerequisites, deployment, verification, teardown, troubleshooting, running the local tests, and the accepted limitations
