# GQLD307: Callback signature mismatch

- Cause: `ready?`, `authorized?`, or an enabled experimental execution callback has an incompatible signature.
- Runtime impact: callback dispatch fails before or during resolution.
- Fix: accept the runtime argument set; experimental callbacks must accept their fixed keywords and `**arguments`.
- False positives: forwarding (`...`) callbacks are skipped.
- Suppression: use `graphql-doctor:disable GQLD307`.
