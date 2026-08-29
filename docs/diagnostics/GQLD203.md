# GQLD203: Explicit field method not found

- Cause: `method:` names a method missing from a statically known underlying object class.
- Runtime impact: field execution can raise a method error.
- Fix: correct `method:` or define the target method.
- False positives: opaque underlying objects are reported as GQLD201 instead, without asserting that the method is absent.
- Suppression: use `graphql-doctor:disable GQLD203` when the target is dynamic.
