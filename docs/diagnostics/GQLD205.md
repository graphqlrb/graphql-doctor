# GQLD205: Invalid prepare callback

- Cause: a symbolic `prepare:` method is missing or has the wrong visibility or arity.
- Runtime impact: argument preparation fails before resolver execution.
- Fix: define the named callback as a public instance method taking `value` for object fields, or a class method taking `value, context` for Resolver and Mutation arguments.
- False positives: dynamically defined callbacks cannot be confirmed.
- Suppression: use `graphql-doctor:disable GQLD205`.
