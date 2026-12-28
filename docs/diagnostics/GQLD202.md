# GQLD202: Explicit resolver method not found

- Cause: `resolver_method:` or a resolver class points to a missing method, a resolver or mutation in the schema has no `resolve` method, or `resolve_static:`, `resolve_each:` or `resolve_batch:` to a missing or private class method of the type. An object type does not inherit the class methods of its interfaces; define them in `resolver_methods do ... end` there.
- Runtime impact: executing the field raises a method error.
- Fix: define or rename the resolver method.
- False positives: dynamically installed methods are not visible to static source indexing.
- Suppression: use `graphql-doctor:disable GQLD202` for deliberate metaprogramming.
