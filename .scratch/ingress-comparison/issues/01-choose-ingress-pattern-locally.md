# 01: Choose an ingress pattern on the local path

**What to build:** On the edge stand-in's page I can choose ingress pattern 1, 2 or 3. The response says which pattern served it, the certificate test modes work for each, and the `X-Forwarded-For` hops are labelled correctly for that pattern. It all runs locally against a fake origin gateway that imitates each pattern's forwarding chain. See the spec beside this ticket.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] The edge stand-in takes a target per ingress pattern and calls only configured targets
- [ ] The page offers a pattern choice beside the certificate test modes; pattern 1 is the default and existing links behave as before
- [ ] An unknown pattern, or one with no configured target, is refused with a clear message
- [ ] The returned page names the pattern that served it
- [ ] Hop labels follow each pattern's chain; client-supplied entries stay untrusted; short chains get no invented labels
- [ ] A caller cannot override which pattern's labels are applied
- [ ] The note about the mesh identity at the pod reads correctly for each pattern
- [ ] Local path tests cover the above, and the deployed pattern 1 configuration still works without new required settings
