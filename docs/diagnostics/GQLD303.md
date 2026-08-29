# GQLD303: Optional GraphQL argument is required by Ruby

- Cause: GraphQL may omit an argument but the Ruby method requires its keyword.
- Runtime impact: queries that omit it raise a missing keyword error.
- Fix: use `keyword: nil`, add `default_value:`, use non-null/`:nullable`, or accept `**arguments`.
- False positives: none when runtime argument metadata is available.
- Suppression: use `graphql-doctor:disable GQLD303`.
