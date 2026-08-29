# GQLD201: Resolver method not found

- Cause: no type or resolver method was found for a field without `hash_key:` or `dig:`.
- Runtime impact: GraphQL-Ruby may fall through to the underlying object or raise at execution.
- Fix: define the method or add the owner to `allow_underlying_object`.
- False positives: underlying domain objects are intentionally not guessed; severity is warning.
- Suppression: use `graphql-doctor:disable GQLD201`.
