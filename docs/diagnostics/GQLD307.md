# GQLD307: Callback signature mismatch

- Cause: `ready?`, `authorized?`, `subscribe` or `update` of a subscription, or an enabled experimental execution callback has an incompatible signature.
- Runtime impact: callback dispatch fails before or during resolution. GraphQL-Ruby calls `update` only when it delivers an update, so subscribing still works.
- Fix: accept the runtime argument set; experimental callbacks must accept their fixed keywords and `**arguments`.
- False positives: forwarding (`...`) callbacks are skipped.
- Suppression: use `graphql-doctor:disable GQLD307`.
