# GQLD205: Invalid prepare callback

- Cause: a symbolic `prepare:` method is missing or has the wrong visibility or arity.
- Runtime impact: argument preparation fails before resolver execution.
- Fix: define the named callback without required keywords. GraphQL-Ruby first uses a public Object instance method taking `value`; since 2.1.8, Resolver and Mutation arguments may fall back to a class method taking `value, context`.
- False positives: dynamically defined callbacks cannot be confirmed.
- Suppression: use `graphql-doctor:disable GQLD205`.
