# GQLD202: Explicit resolver method not found

- Cause: `resolver_method:` or a resolver class points to a missing method.
- Runtime impact: executing the field raises a method error.
- Fix: define or rename the resolver method.
- False positives: dynamically installed methods are not visible to static source indexing.
- Suppression: use `graphql-doctor:disable GQLD202` for deliberate metaprogramming.
