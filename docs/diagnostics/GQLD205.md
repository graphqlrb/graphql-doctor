# GQLD205: Invalid prepare callback

- Cause: a symbolic `prepare:` method is missing or does not accept a value and optional context.
- Runtime impact: argument preparation fails before resolver execution.
- Fix: define the callback with one or two positional parameters.
- False positives: dynamically defined callbacks cannot be confirmed.
- Suppression: use `graphql-doctor:disable GQLD205`.
