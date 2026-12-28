# GQLD307: Callback signature mismatch

- Cause: `ready?`, `authorized?`, `subscribe` or `update` of a subscription, or `resolve` or `after_resolve` of a field extension has an incompatible signature.
- Runtime impact: callback dispatch fails before or during resolution. GraphQL-Ruby calls `update` only when it delivers an update, so subscribing still works.
- Fix: accept the runtime argument set. Extensions get `object:`, `arguments:` and `context:`, and `after_resolve` also `value:` and `memo:`. `Execution::Next` passes `objects:` and `values:` instead of `object:` and `value:`. Take the keywords that you do not need as `**`.
- False positives: forwarding (`...`) callbacks are skipped.
- Suppression: use `graphql-doctor:disable GQLD307`.
