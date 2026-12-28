# GQLD101: Schema boot failed

- Cause: the configured environment could not load, the schema constant could not be resolved, or GraphQL-Ruby rejected a definition.
- Location: the line of your application that raised the exception, or the `require:` file if there is none.
- Runtime impact: runtime-backed checks cannot run.
- Fix: correct `require:` and `schema:` in `.graphql-doctor.yml`, or the definition that the message names.
- False positives: none; the underlying exception is included.
- Suppression: not supported because this is an execution failure.
