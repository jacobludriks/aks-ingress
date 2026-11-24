# 05: external-service on App Service reaches AGC, and only it can

**What to build:** The evaluator browses to external-service on App Service and sees their real client chain through AGC to the pod, and can run all three test modes against real AGC. AGC's frontend accepts traffic only from external-service's outbound addresses, so a direct request from the operator's machine is blocked even with a valid certificate.

Test the source restriction as soon as external-service reaches AGC: the documentation doesn't confirm which source IP the NSG sees for same-region App Service traffic. If the allowlist doesn't behave as expected, go back to the user before changing the design.

**Blocked by:** 02 (Certificate test modes), 04 (AGC publishes container-service with mTLS)

**Status:** ready-for-agent

- [ ] external-service is deployed as published code to Linux App Service `B1`, HTTPS only, with no VNet integration and no sign-in
- [ ] Its certificates are read from a public-network Key Vault using its managed identity and RBAC
- [ ] The page shows the evaluator's public IP and the external-service outbound IP correctly labelled, and `True-Client-IP` reaching the pod
- [ ] All three test modes behave as expected against real AGC
- [ ] The association-subnet NSG allows HTTPS from the app's full possible outbound IP list, allows `AzureLoadBalancer`, denies other inbound, and adds no outbound deny rules
- [ ] The allowlist is derived from the app's current list on every deploy
- [ ] An optional deploy parameter limits access to external-service to the operator's IP
- [ ] The verify script reports pass or fail for: proxied request shows the full chain, the test modes, and a direct request from the operator's machine with a valid certificate blocked (certificate rejection checks now go through external-service)
- [ ] Teardown covers everything added
