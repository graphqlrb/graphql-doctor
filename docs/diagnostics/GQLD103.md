# GQLD103: Dynamic definition

- Cause: a field or argument is declared under a loop, condition, include, or unsupported macro.
- Runtime impact: none. The methods of such fields are still checked against the runtime schema, but a missing method is not reported, and a message may point at the type instead of the field.
- Fix: use a literal GraphQL DSL declaration when source mapping is required.
- False positives: intentional metaprogramming is expected; the check is off by default.
- Suppression: use `graphql-doctor:disable GQLD103`.
