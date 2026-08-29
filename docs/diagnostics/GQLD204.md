# GQLD204: Resolver method is not public

- Cause: a resolver target is declared private or protected.
- Runtime impact: GraphQL-Ruby uses public dispatch and cannot call it.
- Fix: make the method public or point the field at a public method.
- False positives: none for statically declared visibility.
- Suppression: use `graphql-doctor:disable GQLD204` only with a custom dispatch layer.
