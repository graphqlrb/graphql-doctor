# GQLD203: Explicit field method not found

- Cause: `method:` names a method that could not be mapped on the known owner.
- Runtime impact: field execution can raise a method error.
- Fix: correct `method:` or define the target method.
- False positives: an opaque underlying object may provide the method.
- Suppression: use `graphql-doctor:disable GQLD203` when the target is dynamic.
