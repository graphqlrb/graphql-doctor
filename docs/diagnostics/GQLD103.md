# GQLD103: Dynamic definition

- Cause: a field or argument is declared under a loop, condition, include, or unsupported macro.
- Runtime impact: no contract error is asserted; source mapping is incomplete.
- Fix: use a literal GraphQL DSL declaration when source mapping is required.
- False positives: intentional metaprogramming is expected; the check is off by default.
- Suppression: use `graphql-doctor:disable GQLD103`.
