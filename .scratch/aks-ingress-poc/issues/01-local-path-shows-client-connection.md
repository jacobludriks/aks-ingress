# 01: Local path shows the client connection

**What to build:** On a developer machine, with no Azure, a caller browses external-service and gets back container-service's HTML page describing the connection. A fake AGC sits between the two services, serves TLS, requires a client certificate from a CA generated during the test run, and adds the forwarding headers AGC adds. The page shows the route taken, and external-service shows what it sent beside what container-service received. See the spec (`../spec.md`) for header handling, hop labelling and Seam 1.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] Both services are .NET 10, and the repo is under git with certificates and private keys ignored
- [ ] The container-service page shows TCP peer address, `X-Forwarded-For` hops, `True-Client-IP`, `X-Forwarded-Proto`, `X-Request-Id`, `X-Forwarded-Client-Cert`, all raw headers and pod name
- [ ] Hops are labelled from the right (external-service outbound address, then end user); anything further left is marked untrusted; short or empty chains get no invented labels
- [ ] The page states that the pod sees AGC's mesh identity, not external-service's client certificate
- [ ] All header values are HTML-encoded
- [ ] external-service appends the end user's IP to `X-Forwarded-For` without duplicating the hop the App Service front end already supplies (with or without a port), and overwrites any incoming `True-Client-IP`
- [ ] external-service calls only its configured target, presents its client certificate, and trusts only the private CA for a configured hostname used for SNI and `Host`, independent of the address it connects to
- [ ] external-service shows what it sent beside the returned page
- [ ] Seam 1 tests run both services and the fake AGC on real local ports and assert only on what external-service returns, including a spoofed `True-Client-IP`, hostile header values and short chains
