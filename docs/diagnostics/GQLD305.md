# GQLD305: Unknown optional Ruby keyword

- Cause: an optional Ruby keyword has no known GraphQL argument or extra.
- Runtime impact: usually none; an extension may supply it.
- Fix: remove stale parameters or declare the source of the keyword.
- False positives: extension-provided keywords are common; the check is off by default.
- Suppression: use `graphql-doctor:disable GQLD305`.
