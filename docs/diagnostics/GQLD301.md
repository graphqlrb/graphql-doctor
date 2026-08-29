# GQLD301: GraphQL keyword is not accepted

- Cause: a runtime argument keyword or extra is absent from the Ruby signature.
- Runtime impact: resolver dispatch raises an unknown keyword error.
- Fix: accept the reported keyword or `**arguments`; respect `loads:` and `as:` conversions.
- False positives: dynamic forwarding is skipped automatically.
- Suppression: use `graphql-doctor:disable GQLD301`.
