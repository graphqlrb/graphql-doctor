# GQLD306: GraphQL extra is not accepted

- Cause: `extras:` adds a keyword absent from the resolver signature.
- Runtime impact: resolver dispatch raises an unknown keyword error.
- Fix: accept the named extra or `**arguments`.
- False positives: none when runtime extras are reflected.
- Suppression: use `graphql-doctor:disable GQLD306`.
