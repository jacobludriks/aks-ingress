# 04: AGC publishes container-service with mTLS

**What to build:** From the operator's machine, a request to the AGC public frontend with the client certificate returns the container-service page, carried to the pod over Istio mTLS. Requests with no certificate or a rogue-CA certificate are rejected. Deploy, verify and teardown scripts are extended to cover this.

The frontend is reachable from any IP until ticket 05 adds the source restriction; mTLS is the only control in this ticket.

**Blocked by:** 03 (container-service running in the private mesh)

**Status:** ready-for-agent

- [ ] A script generates the private CA, server certificate for the made-up hostname, client certificate, and a rogue CA with its own client certificate, without writing anything sensitive into source control
- [ ] Bicep creates the AGC resource, public frontend, delegated subnet association and ALB Controller identity
- [ ] ALB Controller and the Service Mesh Extension are installed with Helm at pinned versions confirmed to match each other and the Istio add-on revision
- [ ] Gateway, HTTPRoute and FrontendTLSPolicy are installed with Helm; the server certificate and CA are Kubernetes Secrets created by the deploy script
- [ ] The returned page shows `X-Forwarded-Client-Cert` with AGC's mesh identity
- [ ] The verify script reports pass or fail for: valid certificate succeeds, no certificate rejected, rogue-CA certificate rejected
- [ ] The way AGC signals a rejection (TLS failure or HTTP status) is recorded under Comments, and the fake AGC and test modes' expectations are adjusted if they differ
- [ ] Teardown covers everything added
