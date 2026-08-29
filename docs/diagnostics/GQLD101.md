# GQLD101: Schema boot failed

- Cause: the configured environment could not load or the schema constant could not be resolved.
- Runtime impact: runtime-backed checks cannot run.
- Fix: correct `require:` and `schema:` in `.graphql-doctor.yml`.
- False positives: none; the underlying exception is included.
- Suppression: not supported because this is an execution failure.
