# GQLD102: Source-only field

- Cause: a statically declared field is absent from the selected runtime schema.
- Runtime impact: the field is not queryable in that schema.
- Fix: register its owner or remove the declaration.
- False positives: visibility rules and multiple schemas can cause this; the check is off by default.
- Suppression: use `graphql-doctor:disable GQLD102` or disable the check in configuration.
