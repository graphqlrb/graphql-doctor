# GQLD201: Resolver method not found

- Cause: no type or resolver method was found for a field without `hash_key:` or `dig:`, or the schema uses `Execution::Next` by default, which neither calls the method of the type nor reads a Hash without `hash_key:`. This includes the payload fields of a mutation whose `resolve` returns a Hash.
- Runtime impact: GraphQL-Ruby may fall through to the underlying object or raise at execution.
- Fix: define the method, name the class of the objects with `def self.object_class = Post` in the type, or add the owner to `allow_underlying_object`.
- False positives: underlying domain objects are intentionally not guessed; severity is warning.
- Suppression: use `graphql-doctor:disable GQLD201`.
