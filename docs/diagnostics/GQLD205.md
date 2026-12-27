# GQLD205: Invalid or ignored prepare or load method

- Cause: a symbolic `prepare:` method is missing or has the wrong visibility or arity. Or `Execution::Next` is the default of the schema, which calls neither the method that `prepare:` names nor a custom `load_...` method of a resolver or mutation.
- Runtime impact: argument preparation fails before resolver execution. `Execution::Next` raises nothing: it passes on the value unprepared, or the object from `Schema.object_from_id`, so checks in these methods are skipped.
- Fix: define the named callback without required keywords. GraphQL-Ruby first uses a public Object instance method taking `value`; since 2.1.8, Resolver and Mutation arguments may fall back to a class method taking `value, context`. For `Execution::Next`, pass a proc such as `prepare: ->(value, context) { ... }`, which both runtimes call, and move the logic of `load_...` to `object_from_id` or `resolve`. Methods of input objects and `prepare:` in a `RelayClassicMutation` still work.
- False positives: dynamically defined callbacks cannot be confirmed.
- Suppression: use `graphql-doctor:disable GQLD205`.
