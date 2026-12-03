# 02: Certificate test modes

**What to build:** In external-service, the evaluator can choose to connect with the valid client certificate, with no client certificate, or with a certificate from a rogue CA, and gets a clear report of what happened. Demonstrated locally against the fake AGC.

**Blocked by:** 01 (Local path shows the client connection)

**Status:** ready-for-agent

- [x] Three selectable modes: valid, no certificate, rogue CA
- [x] Each mode reports the outcome, whether that is an HTTP status or a TLS failure
- [x] A certificate rejection is distinguishable from the target being unreachable
- [x] Every mode calls only the configured target
- [x] Each mode opens a connection that can't reuse another mode's authenticated connection
- [x] Seam 1 tests cover all three outcomes and the unreachable case

## Comments

### Notes for tickets 04 and 05

**Choosing a mode**

- `?client-certificate=valid|none|rogue` on any path; without it the mode is `valid`. external-service removes the parameter before forwarding. A repeated or unknown value gets HTTP 400 from external-service and no call is made. The result page links to all three modes.

**New settings (05)**

| Setting | Value |
| --- | --- |
| `Agc__RogueClientCertificatePem` | required: PEM certificate and unencrypted key from the rogue CA, with the client authentication EKU |
| `Agc__TimeoutSeconds` | optional, default 20: limit for one call to AGC |

**Reading the outcome (05 verify script)**

`#client-certificate-mode` holds the mode. `#outcome` has a `data-outcome` attribute:

| `data-outcome` | Meaning | external-service status | Other markers |
| --- | --- | --- | --- |
| `http` | the target answered | the target's | `#agc-status`, `iframe#received` |
| `tls-failure` | TCP connected, then the target ended the connection without an HTTP response | 502 | `#agc-failure` (exception chain, including any TLS alert text) |
| `unreachable` | no TCP connection (DNS, refused, or timed out) | 502 | `#agc-failure` |
| `server-certificate-refused` | external-service rejected AGC's certificate | 502 | `#agc-failure` |
| `no-response` | connected, but timed out or the response was unreadable | 502 | `#agc-failure` |

- How real AGC refuses a missing or rogue certificate is still unobserved. Until it is, accept `tls-failure` or `http` with status 400 for `none` and `rogue`, and require `valid` to give `http` 200 in the same run. 04/05 should record what AGC actually does (the `#agc-failure` text or the status and body) and tighten the check.
- `tls-failure` is inferred from where the connection broke, not from a parsed alert, so something else that accepts TCP and then closes would look the same. That is why the `valid` baseline matters.
- The operator-to-AGC blocked check (spec criterion 3) does not go through external-service, so none of this covers it.

**Connections**

- Every call to AGC opens a new connection with a full handshake; nothing is pooled.
- On Windows, a no-certificate call made after a valid one was authenticated with the valid certificate, despite separate handlers and `AllowTlsResume = false`. `AgcClient` avoids this by giving that mode a `CertificateRevocationCheckMode` the others do not use, so SChannel keeps its credentials apart. The Seam 1 test `No_mode_reuses_what_another_mode_authenticated` covers it. It has only been run on Windows; 05 should run `valid`, `none`, `rogue`, `none` in that order against the App Service (Linux) deployment.

**Fake AGC**

- It refuses bad client certificates during TLS by default, or with HTTP 400 naming the certificate offered (`AgcRefusesClientCertificatesWithHttp400`). It does not advertise a list of acceptable issuers, so that real AGC receives the rogue certificate when it does advertise one rests on .NET sending a configured certificate context regardless. 05 should confirm.
