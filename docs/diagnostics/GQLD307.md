# GQLD307: Callback signature mismatch

- Cause: `ready?`, `authorized?`, or `subscribe` or `update` of a subscription has an incompatible signature.
- Runtime impact: callback dispatch fails before or during resolution. GraphQL-Ruby calls `update` only when it delivers an update, so subscribing still works.
- Fix: accept the runtime argument set.
- False positives: forwarding (`...`) callbacks are skipped.
- Suppression: use `graphql-doctor:disable GQLD307`.
