# GQLD401: Resolver or mutation is unregistered

- Cause: a concrete resolver or mutation class is not referenced by any runtime field.
- Runtime impact: the member is unreachable through the schema.
- Fix: register it or remove dead code; list abstract bases under `abstract_classes`.
- False positives: a different schema may register the class.
- Suppression: use `graphql-doctor:disable GQLD401`.
