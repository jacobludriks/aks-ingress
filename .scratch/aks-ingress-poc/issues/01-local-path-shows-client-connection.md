# 01: Local path shows the client connection

**What to build:** On a developer machine, with no Azure, a caller browses external-service and gets back container-service's HTML page describing the connection. A fake AGC sits between the two services, serves TLS, requires a client certificate from a CA generated during the test run, and adds the forwarding headers AGC adds. The page shows the route taken, and external-service shows what it sent beside what container-service received. See the spec (`../spec.md`) for header handling, hop labelling and Seam 1.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [x] Both services are .NET 10, and the repo is under git with certificates and private keys ignored
- [x] The container-service page shows TCP peer address, `X-Forwarded-For` hops, `True-Client-IP`, `X-Forwarded-Proto`, `X-Request-Id`, `X-Forwarded-Client-Cert`, all raw headers and pod name
- [x] Hops are labelled from the right (external-service outbound address, then end user); anything further left is marked untrusted; short or empty chains get no invented labels
- [x] The page states that the pod sees AGC's mesh identity, not external-service's client certificate
- [x] All header values are HTML-encoded
- [x] external-service appends the end user's IP to `X-Forwarded-For` without duplicating the hop the App Service front end already supplies (with or without a port), and overwrites any incoming `True-Client-IP`
- [x] external-service calls only its configured target, presents its client certificate, and trusts only the private CA for a configured hostname used for SNI and `Host`, independent of the address it connects to
- [x] external-service shows what it sent beside the returned page
- [x] Seam 1 tests run both services and the fake AGC on real local ports and assert only on what external-service returns, including a spoofed `True-Client-IP`, hostile header values and short chains

## Comments

### Notes for later tickets

**Layout**

- `aks-ingress.slnx`, `src/container-service`, `src/external-service`, `tests/LocalPath.Tests`. Run the local tests with `dotnet test aks-ingress.slnx`. Neither service has an `appsettings.json`.
- Each service exposes `<Name>App.Build(args)`, which the tests start in-process on port 0.
- `.gitignore` excludes `certs/` and the usual certificate and key extensions, so generated certificates can go in `certs/`.

**container-service (03, 04)**

- Plain HTTP on whatever `ASPNETCORE_URLS` / `ASPNETCORE_HTTP_PORTS` says (the .NET container images default to 8080). Every GET path returns the page, so `/` works as a probe.
- Pod name is `POD_NAME` if set, otherwise the machine name (the pod name in Kubernetes).
- Don't set `ASPNETCORE_FORWARDEDHEADERS_ENABLED`; it would rewrite the peer address and `X-Forwarded-For`.
- No Dockerfile yet.

**external-service configuration (04, 05)**

| Setting (environment variable form) | Value |
| --- | --- |
| `Agc__Address` | `https://<AGC FQDN>[:port]`, where to connect |
| `Agc__Hostname` | made-up hostname used for SNI, `Host` and server certificate validation (name only, no port) |
| `Agc__ClientCertificatePem` | PEM text containing both the certificate and its unencrypted private key |
| `Agc__CaCertificatePem` | PEM text of the private CA certificate |
| `Edge__FrontEndSuppliesClientAddress` | `true` on App Service, otherwise omit |

- The certificate settings take PEM contents, not file paths, so Key Vault references in app settings can supply them without Key Vault code (not tried against Azure).
- `Edge__FrontEndSuppliesClientAddress=true` is required on App Service: the rightmost `X-Forwarded-For` entry is then taken as the end user, its port is stripped and no second hop is added. 05 should confirm on real App Service that the front end's entry is still in the header when it reaches the app, that is, that the platform has not enabled ASP.NET forwarded-headers processing (`ASPNETCORE_FORWARDEDHEADERS_ENABLED`), which would consume it.
- The certificates issued must carry the usual extended key usage (server / client authentication); the server certificate needs the hostname as a DNS subject alternative name.

**Test modes (02)**

- `AgcClient` owns one connection pool with one client certificate. Give each mode its own handler so connections can't be reused across modes. The rogue certificate will need its own setting.
- `AgcClient.GetAsync` returns `AgcExchange`: what was sent, plus either a response or a failure text. Today a failure gives HTTP 502 and `#agc-failure`; there is no classification of TLS rejection against unreachable, and no connect or request timeout.
- external-service proxies GET only, on every path.
- `FakeAgc` requires a client certificate in the TLS handshake. `TestPki` issues certificates; `LocalPathOptions` selects fault cases.

**Page markers (02, 05 verify script)**

- external-service: `#sent-request`, `#sent-headers`, `#agc-status`, `#agc-failure`, and `iframe#received`, whose `srcdoc` attribute holds the returned page HTML-encoded (decode it before searching).
- container-service: `#pod-name`, `#tcp-peer`, `#true-client-ip`, `#x-forwarded-proto`, `#x-request-id`, `#x-forwarded-client-cert`, `#forwarded-for` (rows of address and label), `#forwarded-for-empty`, `#received-headers`, `#identity-note`.
- Header names in the raw table keep the server's casing (for example `X-Request-ID`); compare case-insensitively.

**Interpretation**

- Short chains: labels are positional from the right, so a single entry is labelled as the outbound address and nothing is labelled as the end user.
