# 02: Certificate test modes

**What to build:** In external-service, the evaluator can choose to connect with the valid client certificate, with no client certificate, or with a certificate from a rogue CA, and gets a clear report of what happened. Demonstrated locally against the fake AGC.

**Blocked by:** 01 (Local path shows the client connection)

**Status:** ready-for-agent

- [ ] Three selectable modes: valid, no certificate, rogue CA
- [ ] Each mode reports the outcome, whether that is an HTTP status or a TLS failure
- [ ] A certificate rejection is distinguishable from the target being unreachable
- [ ] Every mode calls only the configured target
- [ ] Each mode opens a connection that can't reuse another mode's authenticated connection
- [ ] Seam 1 tests cover all three outcomes and the unreachable case
